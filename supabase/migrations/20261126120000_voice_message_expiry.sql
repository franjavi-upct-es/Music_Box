-- Music Box · 7 · Voice messages expire 24 hours after they're played
--
-- Two kinds of family recordings:
--   • Memories: library items in the "memories" category. Kept for good.
--   • Voice messages: short-lived. 24 hours after the box first plays one,
--     the box deletes its copy (docs/BOX_API.md §4) and the server deletes the
--     message and its audio file, which also removes it from the app.
-- Kept anyway: messages an NFC card plays (the card is there to replay them)
-- and anything never played (drafts, messages still on their way).
--
-- The rule is always on, so the unused "tidy up played messages" setting goes.
--
-- The `device-sync` Edge Function calls device_purge_expired_messages on each
-- sync and deletes the returned files with the Storage API (Supabase doesn't
-- allow deleting storage.objects rows from SQL).

alter table public.box_settings drop column tidy_played;

create index messages_played_idx on public.messages (device_id, played_at)
where
status = 'played';

-- Deletes the box's expired voice messages; returns their audio paths.
create function public.device_purge_expired_messages(
    p_serial text, p_secret text
) returns text[]
language plpgsql security definer set search_path = public as $$
declare
  dev uuid := public.device_auth(p_serial, p_secret);
  paths text[];
begin
  with gone as (
    delete from public.messages m
     where m.device_id = dev
       and m.status = 'played'
       and m.played_at < now() - interval '24 hours'
       and m.nfc_card_id is null
       and not exists (select 1 from public.nfc_cards c
                        where c.device_id = dev and c.content_kind = 'message' and c.content_ref = m.id)
    returning m.audio_path
  )
  select coalesce(array_agg(audio_path) filter (where audio_path is not null), '{}') into paths from gone;
  return paths;
end $$;

-- Box API: only the Edge Function (service role), like device_sync.
revoke
execute on function public.device_purge_expired_messages(text, text)
from public, anon, authenticated;

grant
execute on function public.device_purge_expired_messages(
    text, text
) to service_role;
