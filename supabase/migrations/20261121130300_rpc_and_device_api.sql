-- Music Box · 3/5 · App RPCs and the box (firmware) API
-- All functions are SECURITY DEFINER with a fixed search_path and check the
-- caller themselves. The box authenticates with serial + secret, never JWT.

create function public.hash_secret(p text) returns bytea
language sql immutable as $$ select sha256(convert_to(p, 'UTF8')) $$;

-- ------------------------------------------------------------- app RPCs --

-- Onboarding step 2–3: creates the family, makes the caller its administrator
-- and stores the elderly person's profile. Returns ids for the next steps.
create function public.create_family(
    p_display_name text,
    p_relation text,
    p_profile_name text,
    p_language text default 'Español',
    p_genres text[] default '{}',
    p_birth_date date default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  uid uuid := auth.uid();
  fam uuid;
  prof uuid;
begin
  if uid is null then raise exception 'not_authenticated'; end if;
  insert into public.families (name, created_by) values (trim(p_profile_name) || '''s family', uid) returning id into fam;
  insert into public.members (family_id, user_id, role, display_name, relation, email)
    values (fam, uid, 'administrator', trim(p_display_name), coalesce(p_relation, ''), (select email from auth.users where id = uid));
  insert into public.elderly_profiles (family_id, name, language, favourite_genres, birth_date)
    values (fam, trim(p_profile_name), p_language, p_genres, p_birth_date) returning id into prof;
  return jsonb_build_object('family_id', fam, 'profile_id', prof);
end $$;

-- Onboarding step 4: after the physical confirmation over Bluetooth the box
-- hands the app its serial + one-time claim code. The app claims it here and
-- receives the box's API secret, which it sends back to the box over BLE.
-- The secret is returned exactly once and only its hash is kept.
create function public.claim_device(
    p_family uuid,
    p_serial text,
    p_claim_code text,
    p_profile uuid,
    p_name text,
    p_room text default '',
    p_wifi_name text default null
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  dev uuid;
  secret text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  if public.member_role_in(p_family) is distinct from 'administrator' then raise exception 'forbidden'; end if;
  if not exists (select 1 from public.device_registry where serial = p_serial and claim_code_hash = public.hash_secret(p_claim_code)) then
    raise exception 'invalid_claim_code';
  end if;
  if exists (select 1 from public.devices where serial = p_serial) then raise exception 'already_claimed'; end if;
  if p_profile is not null and not exists (select 1 from public.elderly_profiles where id = p_profile and family_id = p_family) then
    raise exception 'profile_not_in_family';
  end if;

  insert into public.devices (family_id, profile_id, serial, name, room, wifi_name)
    values (p_family, p_profile, p_serial, p_name, coalesce(p_room, ''), p_wifi_name) returning id into dev;
  insert into public.device_secrets (device_id, secret_hash) values (dev, public.hash_secret(secret));
  insert into public.box_settings (device_id) values (dev);
  insert into public.dial_positions (device_id, position, label, kind, category) values
    (dev, 0, 'Music', 'category', 'music'),
    (dev, 1, 'Family messages', 'family_messages', null),
    (dev, 2, 'Radio & Recordings', 'category', 'radio'),
    (dev, 3, 'Well-being', 'category', 'wellbeing');
  return jsonb_build_object('device_id', dev, 'device_secret', secret);
end $$;

-- "Register a new card": opens a 2-minute window in which the next unknown
-- card placed on the box becomes a new (empty) card.
create function public.start_card_registration(
    p_device uuid
) returns timestamptz
language plpgsql security definer set search_path = public as $$
declare
  until_at timestamptz := now() + interval '2 minutes';
begin
  if not public.has_permission(public.family_of_device(p_device), 'change_settings') then raise exception 'forbidden'; end if;
  update public.devices set card_registration_until = until_at where id = p_device;
  return until_at;
end $$;

-- Accepting an invitation (from the email link). The caller's email must match.
create function public.accept_invitation(
    p_token uuid, p_display_name text, p_relation text default ''
) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  inv public.invitations;
  caller_email text := (select email from auth.users where id = auth.uid());
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into inv from public.invitations where token = p_token and accepted_at is null;
  if inv.id is null then raise exception 'invitation_not_found'; end if;
  if lower(inv.email) <> lower(coalesce(caller_email, '')) then raise exception 'invitation_email_mismatch'; end if;
  insert into public.members (family_id, user_id, role, display_name, relation, email)
    values (inv.family_id, auth.uid(), inv.role, trim(p_display_name), coalesce(p_relation, ''), caller_email)
    on conflict (family_id, user_id) do nothing;
  update public.invitations set accepted_at = now() where id = inv.id;
  return inv.family_id;
end $$;

-- -------------------------------------------------------- box API (anon) --

create function public.device_auth(p_serial text, p_secret text) returns uuid
language plpgsql stable security definer set search_path = public as $$
declare
  dev uuid;
begin
  select d.id into dev
    from public.devices d join public.device_secrets s on s.device_id = d.id
   where d.serial = p_serial and s.secret_hash = public.hash_secret(p_secret);
  if dev is null then raise exception 'invalid_device_credentials'; end if;
  return dev;
end $$;

-- Everything the box needs to mirror into its local SQLite. Calling it also
-- counts as a heartbeat. Idempotent: the box replaces its copy each time.
create function public.device_sync(p_serial text, p_secret text) returns jsonb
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
                          'duration_ms', duration_ms, 'scheduled_for', scheduled_for, 'nfc_card_id', nfc_card_id) order by created_at)
                        from public.messages where device_id = dev and status in ('uploaded', 'pending')), '[]'),
    'downloads', coalesce((select jsonb_agg(jsonb_build_object('audio_id', a.id, 'title', a.title, 'audio_path', a.audio_path, 'category', a.category))
                        from public.device_audio da join public.audio_items a on a.id = da.audio_id
                        where da.device_id = dev and da.state <> 'on_device'), '[]')
  );
end $$;

-- Events reported by the box, applied in order. Statuses only move forward.
create function public.device_report(
    p_serial text, p_secret text, p_events jsonb
) returns jsonb
language plpgsql security definer set search_path = public as $$
declare
  dev uuid := public.device_auth(p_serial, p_secret);
  fam uuid := public.family_of_device(dev);
  ev jsonb;
  kind text;
  accepted int := 0;
  created jsonb := '[]';
  new_card uuid;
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
        if exists (select 1 from public.devices where id = dev and card_registration_until > now())
           and not exists (select 1 from public.nfc_cards where device_id = dev and uid = ev->>'uid') then
          insert into public.nfc_cards (family_id, device_id, uid, name)
            values (fam, dev, ev->>'uid', 'New card ' || (select count(*) + 1 from public.nfc_cards where device_id = dev))
            returning id into new_card;
          update public.devices set card_registration_until = null where id = dev;
          created := created || jsonb_build_object('card_id', new_card, 'uid', ev->>'uid');
        end if;
      else
        continue; -- unknown events are ignored (forward compatible)
    end case;
    insert into public.device_events (device_id, kind, payload) values (dev, kind, ev);
    accepted := accepted + 1;
  end loop;
  return jsonb_build_object('accepted', accepted, 'cards_created', created);
end $$;

-- --------------------------------------------------------------- grants --
revoke execute on all functions in schema public from public, anon;

grant
execute on function public.device_sync (text, text) to anon,
authenticated;

grant
execute on function public.device_report (text, text, jsonb) to anon,
authenticated;

grant execute on function
public.create_family(text, text, text, text, text[], date),
public.claim_device(uuid, text, text, uuid, text, text, text),
public.start_card_registration(uuid),
public.accept_invitation(uuid, text, text),
public.is_member(uuid),
public.member_role_in(uuid),
public.has_permission(uuid, public.permission_action),
public.can_delete_message(uuid, uuid),
public.family_of_device(uuid),
public.device_is_online(uuid),
public.try_uuid(text),
public.rule_for(public.member_role, public.permission_action)
to authenticated;

revoke
execute on function public.device_auth (text, text)
from authenticated;

-- Realtime: the app listens for status changes (only on Supabase).
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.messages, public.devices, public.nfc_cards, public.device_audio;
  end if;
end $$;