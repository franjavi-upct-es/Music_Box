-- Music Box · 6 · Security hardening (Supabase security advisor)
--
-- 1. Every function has a fixed search_path (lint 0011).
-- 2. The box API (device_sync / device_report) is only reachable through the
--    `device-sync` Edge Function, which calls it with the service role. Until
--    now anyone holding the public key could call /rest/v1/rpc/device_sync
--    directly (lint 0028). The secret still protected it, but the Edge
--    Function is the one documented endpoint and it signs the audio URLs.
-- 3. Trigger functions can't be called over the API (lint 0029). Triggers keep
--    working: PostgreSQL doesn't check EXECUTE when a trigger fires.
--
-- Functions still callable by signed-in users on purpose: the RPCs the app
-- uses (create_family, claim_device, accept_invitation,
-- start_card_registration) and the helpers the RLS policies call
-- (is_member, has_permission, member_role_in, family_of_device,
-- can_delete_message, device_is_online, normalize_uid). They only answer
-- questions about the caller's own families.

-- ----------------------------------------------------------- 1. search_path --
alter function public.hash_secret(text) set search_path = public;

alter function public.rule_for(public.member_role, public.permission_action) set search_path = public;

alter function public.try_uuid(text) set search_path = public;

alter function public.touch_updated_at() set search_path = public;

alter function public.normalize_uid(text) set search_path = public;

alter function public.nfc_cards_normalize() set search_path = public;

-- ------------------------------------------------- 2. box API: server only --
revoke
execute on function public.device_sync (text, text)
from public, anon, authenticated;

revoke
execute on function public.device_report (text, text, jsonb)
from public, anon, authenticated;

grant
execute on function public.device_sync (text, text) to service_role;

grant
execute on function public.device_report (text, text, jsonb) to service_role;

-- --------------------------------------------- 3. trigger functions: no RPC --
revoke
execute on function public.keep_one_admin ()
from public, anon, authenticated;

revoke
execute on function public.message_initial_status ()
from public, anon, authenticated;

revoke
execute on function public.touch_updated_at ()
from public, anon, authenticated;

revoke
execute on function public.nfc_cards_normalize ()
from public, anon, authenticated;