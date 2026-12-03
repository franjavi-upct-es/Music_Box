-- Music Box · 5 · Phone-registered NFC cards and library uploads
--
-- 1. One UID format everywhere ("04:A3:5B:1C"), whether the box or the phone
--    read the card, so the same card can't be registered twice.
-- 2. The app may add a card it read itself (same permission as editing cards),
--    so cards can be registered while the box is offline.
-- 3. The audio bucket only accepts audio/images up to 50 MB.

-- ------------------------------------------------------------ card UIDs --
-- Mirrors normalizeUid() in lib/data/nfc/phone_nfc.dart.
create or replace function public.normalize_uid(raw text) returns text
language sql immutable as $$
  select case
    when hex is null or length(hex) % 2 = 1 or length(hex) not between 8 and 20 then null
    else array_to_string(array(select substr(hex, i, 2) from generate_series(1, length(hex), 2) as i), ':')
  end
  from (select upper(regexp_replace(raw, '[^0-9a-fA-F]', '', 'g')) as hex) h
$$;

create or replace function public.nfc_cards_normalize() returns trigger
language plpgsql as $$
begin
  new.uid := public.normalize_uid(new.uid);
  if new.uid is null then
    raise exception 'invalid_card_uid' using errcode = '22023';
  end if;
  return new;
end $$;

-- Existing rows first (they were written by the box in this format already).
update public.nfc_cards
set
    uid = public.normalize_uid (uid)
where
    public.normalize_uid (uid) is not null;

create trigger nfc_cards_normalize before insert or update of uid on public.nfc_cards
  for each row execute function public.nfc_cards_normalize();

-- ---------------------------------------------------- cards from the app --
create policy cards_insert_app on public.nfc_cards for
insert
with
    check (
        public.has_permission (family_id, 'change_settings')
        and public.family_of_device (device_id) = family_id
    );

-- The box compares normalised UIDs when it reports a card.
create or replace function public.device_report(p_serial text, p_secret text, p_events jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  dev uuid := public.device_auth(p_serial, p_secret);
  fam uuid := public.family_of_device(dev);
  ev jsonb;
  kind text;
  accepted int := 0;
  created jsonb := '[]';
  new_card uuid;
  nuid text;
begin
  update public.devices set last_seen_at = now() where id = dev;
  for ev in select * from jsonb_array_elements(coalesce(p_events, '[]')) loop
    kind := ev->>'type';
    case kind
      when 'heartbeat' then
        update public.devices set
          storage_used_bytes  = coalesce((ev->>'storage_used_bytes')::bigint, storage_used_bytes),
          storage_total_bytes = coalesce((ev->>'storage_total_bytes')::bigint, storage_total_bytes),
          software_version    = coalesce(ev->>'software_version', software_version),
          wifi_name           = coalesce(ev->>'wifi_name', wifi_name)
        where id = dev;
      when 'message_delivered' then
        update public.messages set status = 'delivered', delivered_at = coalesce(delivered_at, now())
         where id = public.try_uuid(ev->>'message_id') and device_id = dev and status in ('uploaded', 'pending');
      when 'message_played' then
        update public.messages set status = 'played', played_at = coalesce((ev->>'at')::timestamptz, now()),
               delivered_at = coalesce(delivered_at, now())
         where id = public.try_uuid(ev->>'message_id') and device_id = dev and status in ('uploaded', 'pending', 'delivered');
      when 'audio_progress' then
        update public.device_audio set state = 'downloading', progress = least(greatest((ev->>'progress')::real, 0), 1)
         where device_id = dev and audio_id = public.try_uuid(ev->>'audio_id') and state <> 'on_device';
      when 'audio_stored' then
        insert into public.device_audio (device_id, audio_id, state, progress)
          values (dev, public.try_uuid(ev->>'audio_id'), 'on_device', 1)
          on conflict (device_id, audio_id) do update set state = 'on_device', progress = 1;
      when 'audio_removed' then
        delete from public.device_audio where device_id = dev and audio_id = public.try_uuid(ev->>'audio_id');
      when 'routine_ran' then
        update public.routines set last_run_at = coalesce((ev->>'at')::timestamptz, now())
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
  end loop;
  return jsonb_build_object('accepted', accepted, 'cards_created', created);
end $$;

-- ------------------------------------------------------- storage limits --
update storage.buckets
   set file_size_limit = 52428800, -- 50 MB, same as maxUploadBytes in the app
       allowed_mime_types = array[
         'audio/mpeg', 'audio/mp4', 'audio/aac', 'audio/x-m4a', 'audio/wav', 'audio/x-wav',
         'audio/ogg', 'audio/flac', 'audio/webm', 'image/jpeg', 'image/png', 'image/webp']
 where id = 'audio';

grant
execute on function public.normalize_uid (text) to authenticated;
