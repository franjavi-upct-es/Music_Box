-- Music Box · 4/5 · Storage
-- One private bucket. Paths: <family_id>/<messages|library|photos>/<file>
-- Families only see their own folder; writing depends on the permission.

insert into
    storage.buckets (id, name, public)
values ('audio', 'audio', false) on conflict (id) do nothing;

create policy audio_objects_read on storage.objects for select to authenticated using (
  bucket_id = 'audio'
  and public.is_member(public.try_uuid((storage.foldername(name))[1])));

create policy audio_objects_upload on storage.objects for insert to authenticated with check (
  bucket_id = 'audio'
  and case (storage.foldername(name))[2]
        when 'messages' then public.has_permission(public.try_uuid((storage.foldername(name))[1]), 'add_messages')
        when 'library'  then public.has_permission(public.try_uuid((storage.foldername(name))[1]), 'manage_music')
        when 'photos'   then public.has_permission(public.try_uuid((storage.foldername(name))[1]), 'change_settings')
        else false
      end);

create policy audio_objects_delete on storage.objects for delete to authenticated using (
  bucket_id = 'audio'
  and case (storage.foldername(name))[2]
        when 'messages' then owner = auth.uid()
                          or public.member_role_in(public.try_uuid((storage.foldername(name))[1])) = 'administrator'
        when 'library'  then public.has_permission(public.try_uuid((storage.foldername(name))[1]), 'manage_music')
        when 'photos'   then public.has_permission(public.try_uuid((storage.foldername(name))[1]), 'change_settings')
        else false
      end);
