-- Music Box · 2/5 · Permissions and row-level security
-- Mirrors lib/domain/family.dart (PermissionPolicy). The app only hides what
-- a role cannot do; these policies are what actually prevent it.

-- ------------------------------------------------------------- helpers --
create function public.try_uuid(p text) returns uuid
language plpgsql immutable as $$
begin
  return p::uuid;
exception when others then
  return null;
end $$;

create function public.member_role_in(p_family uuid) returns public.member_role
language sql stable security definer set search_path = public as $$
  select role from public.members where family_id = p_family and user_id = auth.uid()
$$;

create function public.is_member(p_family uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.members where family_id = p_family and user_id = auth.uid())
$$;

-- The fixed policy table: 'always' | 'own_only' | 'never' | 'optional_on' | 'optional_off'.
create function public.rule_for(p_role public.member_role, p_action public.permission_action) returns text
language sql immutable as $$
  select case
    when p_role = 'administrator' then 'always'
    when p_role = 'family' then case p_action
      when 'add_messages'    then 'always'
      when 'delete_messages' then 'own_only'
      when 'manage_music'    then 'always'
      when 'change_routines' then 'optional_off'
      else 'never' end                     -- add_people, change_settings
    else case p_action                     -- caregiver
      when 'add_people'      then 'never'
      when 'add_messages'    then 'optional_on'
      when 'manage_music'    then 'optional_on'
      when 'change_routines' then 'optional_on'
      else 'optional_off' end              -- delete_messages, change_settings
  end
$$;

create function public.has_permission(p_family uuid, p_action public.permission_action) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare
  r public.member_role := public.member_role_in(p_family);
  rule text;
begin
  if r is null then return false; end if;
  rule := public.rule_for(r, p_action);
  return case rule
    when 'always' then true
    when 'own_only' then true
    when 'never' then false
    else coalesce(
      (select allowed from public.role_permissions where family_id = p_family and role = r and action = p_action),
      rule = 'optional_on')
  end;
end $$;

-- Family members may delete only their own messages; others need the permission.
create function public.can_delete_message(p_family uuid, p_sender uuid) returns boolean
language plpgsql stable security definer set search_path = public as $$
declare
  r public.member_role := public.member_role_in(p_family);
begin
  if r is null then return false; end if;
  if public.rule_for(r, 'delete_messages') = 'own_only' then return p_sender = auth.uid(); end if;
  return public.has_permission(p_family, 'delete_messages');
end $$;

create function public.family_of_device(p_device uuid) returns uuid
language sql stable security definer set search_path = public as $$
  select family_id from public.devices where id = p_device
$$;

create function public.device_is_online(p_device uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select last_seen_at > now() - interval '2 minutes' from public.devices where id = p_device), false)
$$;

-- Only optional cells of the table can be overridden.
alter table public.role_permissions
add constraint role_permissions_only_optional check (
    public.rule_for (role, action) like 'optional%'
);

-- ------------------------------------------------------ table triggers --
-- A family always keeps at least one administrator.
create function public.keep_one_admin() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if old.role = 'administrator'
     and (tg_op = 'DELETE' or new.role <> 'administrator')
     and (select count(*) from public.members where family_id = old.family_id and role = 'administrator') = 1 then
    raise exception 'last_admin' using hint = 'A family must keep at least one administrator.';
  end if;
  return coalesce(new, old);
end $$;

create trigger members_keep_one_admin before update or delete on public.members
  for each row execute function public.keep_one_admin();

-- Sending to a box that is offline makes the message Pending straight away.
-- The sender's name comes from the membership, never from the client.
create function public.message_initial_status() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  if tg_op = 'INSERT' then
    new.sender_name := coalesce(
      (select display_name from public.members where family_id = new.family_id and user_id = new.sender_id),
      new.sender_name);
  end if;
  if new.status = 'uploaded' and not public.device_is_online(new.device_id) then
    new.status := 'pending';
  end if;
  return new;
end $$;

create trigger messages_initial_status before insert or update of status on public.messages
  for each row execute function public.message_initial_status();

-- ------------------------------------------------------------ policies --
alter table public.families enable row level security;

alter table public.members enable row level security;

alter table public.elderly_profiles enable row level security;

alter table public.device_registry enable row level security;

alter table public.devices enable row level security;

alter table public.device_secrets enable row level security;

alter table public.messages enable row level security;

alter table public.audio_items enable row level security;

alter table public.device_audio enable row level security;

alter table public.playlists enable row level security;

alter table public.playlist_items enable row level security;

alter table public.routines enable row level security;

alter table public.nfc_cards enable row level security;

alter table public.dial_positions enable row level security;

alter table public.box_settings enable row level security;

alter table public.role_permissions enable row level security;

alter table public.invitations enable row level security;

alter table public.device_events enable row level security;
-- device_registry and device_secrets: no policies → invisible to clients.

create policy families_read on public.families for
select using (public.is_member (id));

create policy families_rename on public.families for
update using (
    public.member_role_in (id) = 'administrator'
)
with
    check (
        public.member_role_in (id) = 'administrator'
    );

create policy members_read on public.members for
select using (public.is_member (family_id));

create policy members_manage on public.members for
update using (
    public.has_permission (family_id, 'add_people')
)
with
    check (
        public.has_permission (family_id, 'add_people')
    );

create policy members_remove on public.members for delete using (
    public.has_permission (family_id, 'add_people')
    or user_id = auth.uid ()
);

create policy profiles_read on public.elderly_profiles for
select using (public.is_member (family_id));

create policy profiles_write on public.elderly_profiles for all using (
    public.has_permission (family_id, 'change_settings')
)
with
    check (
        public.has_permission (family_id, 'change_settings')
    );

create policy devices_read on public.devices for
select using (public.is_member (family_id));

create policy devices_update on public.devices for
update using (
    public.has_permission (family_id, 'change_settings')
)
with
    check (
        public.has_permission (family_id, 'change_settings')
    );

create policy messages_read on public.messages for
select using (public.is_member (family_id));

create policy messages_send on public.messages for
insert
with
    check (
        public.has_permission (family_id, 'add_messages')
        and sender_id = auth.uid ()
        -- 'pending' because the BEFORE trigger runs first when the box is offline.
        and status in (
            'draft',
            'uploaded',
            'pending'
        )
        and public.family_of_device (device_id) = family_id
    );

create policy messages_edit_draft on public.messages for
update using (
    sender_id = auth.uid ()
    and status = 'draft'
)
with
    check (
        sender_id = auth.uid ()
        and status in (
            'draft',
            'uploaded',
            'pending'
        )
        and public.has_permission (family_id, 'add_messages')
    );

create policy messages_delete on public.messages for delete using (
    public.can_delete_message (family_id, sender_id)
);

create policy audio_read on public.audio_items for
select using (public.is_member (family_id));

create policy audio_write on public.audio_items for all using (
    public.has_permission (family_id, 'manage_music')
)
with
    check (
        public.has_permission (family_id, 'manage_music')
    );

create policy device_audio_read on public.device_audio for
select using (
        public.is_member (
            public.family_of_device (device_id)
        )
    );

create policy device_audio_request on public.device_audio for
insert
with
    check (
        public.has_permission (
            public.family_of_device (device_id),
            'manage_music'
        )
        and state = 'not_on_device'
    );

create policy device_audio_remove on public.device_audio for delete using (
    public.has_permission (
        public.family_of_device (device_id),
        'manage_music'
    )
);

create policy playlists_read on public.playlists for
select using (public.is_member (family_id));

create policy playlists_write on public.playlists for all using (
    public.has_permission (family_id, 'manage_music')
)
with
    check (
        public.has_permission (family_id, 'manage_music')
    );

create policy playlist_items_read on public.playlist_items for
select using (
        public.is_member (
            (
                select family_id
                from public.playlists p
                where
                    p.id = playlist_id
            )
        )
    );

create policy playlist_items_write on public.playlist_items for all using (
    public.has_permission (
        (
            select family_id
            from public.playlists p
            where
                p.id = playlist_id
        ),
        'manage_music'
    )
)
with
    check (
        public.has_permission (
            (
                select family_id
                from public.playlists p
                where
                    p.id = playlist_id
            ),
            'manage_music'
        )
    );

create policy routines_read on public.routines for
select using (public.is_member (family_id));

create policy routines_write on public.routines for all using (
    public.has_permission (family_id, 'change_routines')
)
with
    check (
        public.has_permission (family_id, 'change_routines')
        and public.family_of_device (device_id) = family_id
    );

create policy cards_read on public.nfc_cards for
select using (public.is_member (family_id));

create policy cards_update on public.nfc_cards for
update using (
    public.has_permission (family_id, 'change_settings')
)
with
    check (
        public.has_permission (family_id, 'change_settings')
    );

create policy cards_delete on public.nfc_cards for delete using (
    public.has_permission (family_id, 'change_settings')
);
-- Cards are created only by the box (device_report → card_read).

create policy dial_read on public.dial_positions for
select using (
        public.is_member (
            public.family_of_device (device_id)
        )
    );

create policy dial_write on public.dial_positions for
update using (
    public.has_permission (
        public.family_of_device (device_id),
        'change_settings'
    )
)
with
    check (
        public.has_permission (
            public.family_of_device (device_id),
            'change_settings'
        )
    );

create policy settings_read on public.box_settings for
select using (
        public.is_member (
            public.family_of_device (device_id)
        )
    );

create policy settings_write on public.box_settings for
update using (
    public.has_permission (
        public.family_of_device (device_id),
        'change_settings'
    )
)
with
    check (
        public.has_permission (
            public.family_of_device (device_id),
            'change_settings'
        )
    );

create policy role_permissions_read on public.role_permissions for
select using (public.is_member (family_id));

create policy role_permissions_write on public.role_permissions for all using (
    public.member_role_in (family_id) = 'administrator'
)
with
    check (
        public.member_role_in (family_id) = 'administrator'
    );

create policy invitations_read on public.invitations for
select using (
        public.has_permission (family_id, 'add_people')
    );

create policy invitations_create on public.invitations for
insert
with
    check (
        public.has_permission (family_id, 'add_people')
        and invited_by = auth.uid ()
    );

create policy invitations_cancel on public.invitations for delete using (
    public.has_permission (family_id, 'add_people')
);

create policy events_read on public.device_events for
select using (
        public.is_member (
            public.family_of_device (device_id)
        )
    );

-- --------------------------------------------------------------- grants --
grant usage on schema public to anon, authenticated;

grant
select,
insert
,
update,
delete on all tables in schema public to authenticated;

revoke all on public.device_registry,
public.device_secrets
from anon, authenticated;
-- Clients may only rename a box, move it to another room or another profile.
revoke update on public.devices from authenticated;

grant
update (name, room, profile_id) on public.devices to authenticated;
-- Message status changes after sending are reserved for the box (device API).
revoke update on public.messages from authenticated;

grant
update (
    title,
    description,
    status,
    scheduled_for,
    nfc_card_id
) on public.messages to authenticated;
