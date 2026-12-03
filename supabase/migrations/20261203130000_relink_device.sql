-- Music Box · re-linking a box after a factory reset
--
-- A factory reset (or a re-flash) wipes the box's secret and its audio, but
-- the server still lists the box, so claim_device used to answer
-- already_claimed even to the family that owns it, and there was no way back
-- short of deleting the box and everything set up for it.
--
-- Now an administrator of the family that owns the box can claim it again,
-- with the same proof as the first time: the claim code, which the box only
-- reveals over Bluetooth after Play is pressed on it. The box keeps its id,
-- name, settings, routines, cards and messages; it gets a new secret (the old
-- one stops working) and is sent again what it lost:
--   · voice messages delivered but not yet played go back to Pending;
--   · library audio that was on the box is downloaded again.
-- Another family still gets already_claimed: a box changes hands only after
-- its family removes it.

create or replace function public.claim_device(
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
  owner uuid;
  secret text := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');
begin
  if public.member_role_in(p_family) is distinct from 'administrator' then raise exception 'forbidden'; end if;
  if not exists (select 1 from public.device_registry where serial = p_serial and claim_code_hash = public.hash_secret(p_claim_code)) then
    raise exception 'invalid_claim_code';
  end if;

  -- Lock the row so two phones re-linking at once can't hand out two secrets.
  select id, family_id into dev, owner from public.devices where serial = p_serial for update;
  if dev is not null then
    if owner is distinct from p_family then raise exception 'already_claimed'; end if;

    update public.device_secrets set secret_hash = public.hash_secret(secret) where device_id = dev;
    if not found then
      insert into public.device_secrets (device_id, secret_hash) values (dev, public.hash_secret(secret));
    end if;
    update public.devices
       set wifi_name = coalesce(p_wifi_name, wifi_name),
           card_registration_until = null
     where id = dev;
    update public.messages set status = 'pending'
     where device_id = dev and status = 'delivered';
    update public.device_audio set state = 'not_on_device', progress = 0
     where device_id = dev and state <> 'not_on_device';
    return jsonb_build_object('device_id', dev, 'device_secret', secret, 'relinked', true);
  end if;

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
  return jsonb_build_object('device_id', dev, 'device_secret', secret, 'relinked', false);
end $$;
