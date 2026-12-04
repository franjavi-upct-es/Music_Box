-- Music Box · box sync fixes (found by the app ↔ box ↔ server test run)
--
-- 1. One bad event no longer fails the whole sync. device_report used to
--    apply a batch in one transaction, so a single event the database
--    rejected (an audio_stored for a song deleted while the box was
--    downloading it, a malformed number or date) answered HTTP 500. Both box
--    implementations then resent the same batch forever and the box looked
--    offline for good. Now each event is applied on its own: malformed
--    values fall back to sensible defaults, and an event that still fails is
--    skipped, logged in device_events as 'rejected', and counted in the
--    answer's "rejected".
-- 2. audio_stored / audio_progress only touch the box's own family's audio.
-- 3. device_sync tells the box what it may keep ("keep"): every message and
--    library item still meant for it. The box deletes anything else, so a
--    message the family deletes, or a song removed from the box, goes away
--    on the box too (before, only box → server deletions existed).
-- 4. device_sync gives the file size of each download ("size_bytes"), so a
--    box with little storage can skip what won't fit instead of downloading
--    it, failing and retrying on every sync.
-- 5. remove_device: an administrator can remove a box from the family, so
--    it can be given to someone else ("already_claimed" told people to do
--    this, but there was no way to).

-- ------------------------------------------------------ lenient casting --
create function public.try_timestamptz(p text) returns timestamptz
language plpgsql stable set search_path = public as $$
begin
  return p::timestamptz;
exception when others then
  return null;
end $$;

create function public.try_bigint(p text) returns bigint
language plpgsql immutable set search_path = public as $$
begin
  return p::bigint;
exception when others then
  return null;
end $$;

create function public.try_real(p text) returns real
language plpgsql immutable set search_path = public as $$
begin
  return p::real;
exception when others then
  return null;
end $$;

-- ------------------------------------------------------------ 1 and 2 --
create or replace function public.device_report(p_serial text, p_secret text, p_events jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  dev uuid := public.device_auth(p_serial, p_secret);
  fam uuid := public.family_of_device(dev);
  ev jsonb;
  kind text;
  accepted int := 0;
  rejected int := 0;
  created jsonb := '[]';
  new_card uuid;
  nuid text;
  audio uuid;
  done real; -- not "progress": that is also a device_audio column
begin
  update public.devices set last_seen_at = now() where id = dev;
  for ev in select * from jsonb_array_elements(coalesce(p_events, '[]')) loop
    kind := ev->>'type';
    begin
      case kind
        when 'heartbeat' then
          update public.devices set
            storage_used_bytes  = coalesce(public.try_bigint(ev->>'storage_used_bytes'), storage_used_bytes),
            storage_total_bytes = coalesce(public.try_bigint(ev->>'storage_total_bytes'), storage_total_bytes),
            software_version    = coalesce(ev->>'software_version', software_version),
            wifi_name           = coalesce(ev->>'wifi_name', wifi_name)
          where id = dev;
        when 'message_delivered' then
          update public.messages set status = 'delivered', delivered_at = coalesce(delivered_at, now())
           where id = public.try_uuid(ev->>'message_id') and device_id = dev and status in ('uploaded', 'pending');
        when 'message_played' then
          update public.messages set status = 'played',
                 played_at = least(coalesce(public.try_timestamptz(ev->>'at'), now()), now()),
                 delivered_at = coalesce(delivered_at, now())
           where id = public.try_uuid(ev->>'message_id') and device_id = dev and status in ('uploaded', 'pending', 'delivered');
        when 'audio_progress' then
          done := public.try_real(ev->>'progress');
          if done is not null then
            update public.device_audio set state = 'downloading', progress = least(greatest(done, 0), 1)
             where device_id = dev and audio_id = public.try_uuid(ev->>'audio_id') and state <> 'on_device';
          end if;
        when 'audio_stored' then
          -- Only the family's own audio, and only if it still exists (it may
          -- have been deleted while the box was downloading it).
          select a.id into audio from public.audio_items a
           where a.id = public.try_uuid(ev->>'audio_id') and a.family_id = fam;
          if audio is not null then
            insert into public.device_audio (device_id, audio_id, state, progress)
              values (dev, audio, 'on_device', 1)
              on conflict (device_id, audio_id) do update set state = 'on_device', progress = 1;
          end if;
        when 'audio_removed' then
          delete from public.device_audio where device_id = dev and audio_id = public.try_uuid(ev->>'audio_id');
        when 'routine_ran' then
          update public.routines set last_run_at = least(coalesce(public.try_timestamptz(ev->>'at'), now()), now())
           where id = public.try_uuid(ev->>'routine_id') and device_id = dev;
        when 'card_read' then
          nuid := public.normalize_uid(ev->>'uid');
          if nuid is not null
             and exists (select 1 from public.devices where id = dev and card_registration_until > now())
             and not exists (select 1 from public.nfc_cards where device_id = dev and uid = nuid) then
            insert into public.nfc_cards (family_id, device_id, uid, name)
              values (fam, dev, nuid, 'New card ' || (select count(*) + 1 from public.nfc_cards where device_id = dev))
              returning id into new_card;
            update public.devices set card_registration_until = null where id = dev;
            created := created || jsonb_build_object('card_id', new_card, 'uid', nuid);
          end if;
        else
          continue; -- unknown events are ignored (forward compatible)
      end case;
      insert into public.device_events (device_id, kind, payload) values (dev, kind, ev);
      accepted := accepted + 1;
    exception when others then
      -- Skip it: resending it would fail the same way on every sync.
      rejected := rejected + 1;
      insert into public.device_events (device_id, kind, payload)
        values (dev, 'rejected', jsonb_build_object('event', ev, 'error', sqlerrm));
    end;
  end loop;
  return jsonb_build_object('accepted', accepted, 'rejected', rejected, 'cards_created', created);
end $$;

-- ------------------------------------------------------------ 3 and 4 --
-- Size of a file in the audio bucket, as Storage recorded it (null if unknown).
create function public.audio_size(p_path text) returns bigint
language sql stable security definer set search_path = public as $$
  select public.try_bigint(o.metadata->>'size') from storage.objects o
   where o.bucket_id = 'audio' and o.name = p_path
$$;

create or replace function public.device_sync(p_serial text, p_secret text) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  dev uuid := public.device_auth(p_serial, p_secret);
  d public.devices;
begin
  update public.devices set last_seen_at = now() where id = dev returning * into d;
  return jsonb_build_object(
    'server_time', now(),
    'device', jsonb_build_object('id', d.id, 'name', d.name, 'card_registration_open', coalesce(d.card_registration_until > now(), false)),
    'settings', (select to_jsonb(s) - 'device_id' - 'updated_at' from public.box_settings s where s.device_id = dev),
    'dial', coalesce((select jsonb_agg(jsonb_build_object('position', position, 'label', label, 'kind', kind, 'category', category) order by position)
                        from public.dial_positions where device_id = dev), '[]'),
    'routines', coalesce((select jsonb_agg(jsonb_build_object(
                          'id', id, 'name', name, 'minute_of_day', minute_of_day, 'weekdays', weekdays,
                          'content_kind', content_kind, 'content_ref', content_ref, 'content_label', content_label,
                          'duration_min', duration_min, 'missed_policy', missed_policy, 'paused_until', paused_until))
                        from public.routines where device_id = dev and is_active), '[]'),
    'cards', coalesce((select jsonb_agg(jsonb_build_object(
                          'id', id, 'uid', uid, 'name', name, 'mode', mode, 'content_kind', content_kind,
                          'content_ref', content_ref, 'content_label', content_label, 'category', category))
                        from public.nfc_cards where device_id = dev and is_active), '[]'),
    'messages', coalesce((select jsonb_agg(jsonb_build_object(
                          'id', id, 'title', title, 'sender_name', sender_name, 'audio_path', audio_path,
                          'size_bytes', public.audio_size(audio_path),
                          'duration_ms', duration_ms, 'scheduled_for', scheduled_for, 'nfc_card_id', nfc_card_id) order by created_at)
                        from public.messages where device_id = dev and status in ('uploaded', 'pending')), '[]'),
    'downloads', coalesce((select jsonb_agg(jsonb_build_object(
                          'audio_id', a.id, 'title', a.title, 'audio_path', a.audio_path, 'category', a.category,
                          'size_bytes', public.audio_size(a.audio_path)))
                        from public.device_audio da join public.audio_items a on a.id = da.audio_id
                        where da.device_id = dev and da.state <> 'on_device'), '[]'),
    -- Everything the box may keep. Anything else it holds was deleted by the
    -- family (or removed from this box) and should be deleted on the box.
    'keep', jsonb_build_object(
      'messages', coalesce((select jsonb_agg(id) from public.messages where device_id = dev and status <> 'draft'), '[]'),
      'audio', coalesce((select jsonb_agg(audio_id) from public.device_audio where device_id = dev), '[]'))
  );
end $$;

-- ------------------------------------------------------------------ 5 --
-- Removes a box from the family: its settings, routines, cards and messages
-- go with it. Returns the audio files of those messages so the app can
-- delete them (Storage only deletes through its API). The box finds out on
-- its next sync (invalid_device_credentials), forgets the family and waits
-- to be set up again; its claim code works for any family from then on.
create function public.remove_device(p_device uuid) returns text[]
language plpgsql security definer set search_path = public as $$
declare
  fam uuid := public.family_of_device(p_device);
  paths text[];
begin
  if fam is null then raise exception 'device_not_found'; end if;
  if public.member_role_in(fam) is distinct from 'administrator' then raise exception 'forbidden'; end if;
  select coalesce(array_agg(audio_path) filter (where audio_path is not null), '{}') into paths
    from public.messages where device_id = p_device;
  delete from public.devices where id = p_device;
  return paths;
end $$;

-- ------------------------------------------------------------- grants --
-- New functions are executable by anon and authenticated by default.
revoke execute on function public.try_timestamptz(text) from public, anon, authenticated;
revoke execute on function public.try_bigint(text) from public, anon, authenticated;
revoke execute on function public.try_real(text) from public, anon, authenticated;
revoke execute on function public.audio_size(text) from public, anon, authenticated;
revoke execute on function public.remove_device(uuid) from public, anon;
grant execute on function public.remove_device(uuid) to authenticated;

-- device_report / device_sync keep their grants (service role only):
-- create or replace doesn't change them.
