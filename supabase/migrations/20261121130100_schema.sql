-- Music Box · 1/5 · Schema
-- Families manage one or more boxes for an older person. Everything a family
-- owns carries family_id so row-level security can be checked cheaply.

-- ---------------------------------------------------------------- enums --
create type public.member_role as enum ('administrator', 'family', 'caregiver');

create type public.permission_action as enum (
    'add_messages',
    'delete_messages',
    'manage_music',
    'change_routines',
    'add_people',
    'change_settings'
);

create type public.delivery_status as enum (
    'draft', 'uploaded', 'pending', 'delivered', 'played'
);

create type public.library_category as enum (
    'music', 'radio', 'memories', 'wellbeing'
);

create type public.availability as enum (
    'on_device', 'downloading', 'not_on_device'
);

create type public.card_mode as enum ('direct', 'category');

create type public.content_kind as enum (
    'playlist', 'category', 'message', 'audio', 'family_messages'
);

create type public.missed_policy as enum ('skip', 'play_late');

create type public.playback_order as enum ('in_order', 'shuffle', 'repeat');

-- ------------------------------------------------------------- families --
create table public.families (
    id uuid primary key default gen_random_uuid(),
    name text not null,
    created_by uuid not null references auth.users (id),
    created_at timestamptz not null default now()
);

create table public.members (
    family_id uuid not null references public.families (id) on delete cascade,
    user_id uuid not null references auth.users (id) on delete cascade,
    role public.member_role not null,
    display_name text not null check (
        length(trim(display_name)) > 0
    ),
    relation text not null default '',
    email text,
    joined_at timestamptz not null default now(),
    primary key (family_id, user_id)
);

create index members_user_idx on public.members (user_id);

create table public.elderly_profiles (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    name text not null check (length(trim(name)) > 0),
    language text not null default 'Español',
    favourite_genres text[] not null default '{}',
    birth_date date,
    photo_path text,
    created_at timestamptz not null default now()
);

create index elderly_profiles_family_idx on public.elderly_profiles (family_id);

-- ------------------------------------------------------------- devices --
-- Factory registry: every box ships with a serial and a one-time claim code
-- (only its hash is stored). Not readable by any client.
create table public.device_registry (
    serial text primary key,
    claim_code_hash bytea not null,
    manufactured_at timestamptz not null default now()
);

create table public.devices (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    profile_id uuid references public.elderly_profiles (id) on delete set null,
    serial text not null unique references public.device_registry (serial),
    name text not null,
    room text not null default '',
    wifi_name text,
    software_version text,
    storage_used_bytes bigint not null default 0,
    storage_total_bytes bigint not null default 8000000000,
    last_seen_at timestamptz,
    card_registration_until timestamptz,
    claimed_at timestamptz not null default now()
);

create index devices_family_idx on public.devices (family_id);

-- The box's API secret, hashed. Separate table so no client can ever read it.
create table public.device_secrets (
    device_id uuid primary key references public.devices (id) on delete cascade,
    secret_hash bytea not null
);

-- ------------------------------------------------------------ messages --
create table public.messages (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    device_id uuid not null references public.devices (id) on delete cascade,
    sender_id uuid not null default auth.uid() references auth.users (id),
    sender_name text not null default '',
    title text not null check (length(trim(title)) > 0),
    description text not null default '',
    audio_path text,
    duration_ms integer not null check (
        duration_ms between 1 and 300000
    ),
    status public.delivery_status not null default 'uploaded',
    scheduled_for timestamptz,
    nfc_card_id uuid,
    created_at timestamptz not null default now(),
    delivered_at timestamptz,
    played_at timestamptz
);

create index messages_device_idx on public.messages (
    device_id, created_at desc
);

create index messages_family_idx on public.messages (family_id);

-- ------------------------------------------------------------- library --
create table public.audio_items (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    title text not null check (length(trim(title)) > 0),
    artist text not null default '',
    year integer,
    category public.library_category not null,
    duration_ms integer not null check (duration_ms > 0),
    audio_path text,
    description text not null default '',
    added_by uuid default auth.uid() references auth.users (id),
    created_at timestamptz not null default now()
);

create index audio_items_family_idx on public.audio_items (family_id, category);

-- Which files are physically on which box (spec: only on_device is offline).
create table public.device_audio (
    device_id uuid not null references public.devices (id) on delete cascade,
    audio_id uuid not null references public.audio_items (id) on delete cascade,
    state public.availability not null default 'not_on_device',
    progress real not null default 0 check (progress between 0 and 1),
    requested_at timestamptz not null default now(),
    primary key (device_id, audio_id)
);

create table public.playlists (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    name text not null check (length(trim(name)) > 0),
    mood text not null default 'morning',
    created_at timestamptz not null default now()
);

create table public.playlist_items (
    playlist_id uuid not null references public.playlists (
        id
    ) on delete cascade,
    audio_id uuid not null references public.audio_items (id) on delete cascade,
    position integer not null default 0,
    primary key (playlist_id, audio_id)
);

-- ------------------------------------------------------------ routines --
create table public.routines (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    device_id uuid not null references public.devices (id) on delete cascade,
    name text not null check (length(trim(name)) > 0),
    minute_of_day smallint not null check (minute_of_day between 0 and 1439),
    weekdays smallint[] not null check (
        cardinality(weekdays) > 0 and weekdays <@ '{1,2,3,4,5,6,7}'
    ),
    content_kind public.content_kind not null default 'playlist',
    content_ref uuid,
    content_label text not null,
    duration_min smallint not null check (duration_min between 1 and 240),
    is_active boolean not null default true,
    missed_policy public.missed_policy not null default 'skip',
    paused_until timestamptz,
    created_by uuid default auth.uid() references auth.users (id),
    last_run_at timestamptz,
    updated_at timestamptz not null default now()
);

create index routines_device_idx on public.routines (device_id);

-- --------------------------------------------------- cards, dial, settings --
create table public.nfc_cards (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    device_id uuid not null references public.devices (id) on delete cascade,
    uid text not null,
    name text not null,
    color bigint not null default 4293320911, -- 0xFFE6DCCF
    mode public.card_mode not null default 'direct',
    content_kind public.content_kind,
    content_ref uuid,
    content_label text,
    category public.library_category,
    is_active boolean not null default true,
    registered_at timestamptz not null default now(),
    unique (device_id, uid),
    check (
        mode = 'category'
        or category is null
    ),
    check (
        mode = 'direct'
        or content_label is null
    )
);

create table public.dial_positions (
    device_id uuid not null references public.devices (id) on delete cascade,
    position smallint not null check (position between 0 and 3),
    label text not null,
    kind public.content_kind not null,
    category public.library_category,
    primary key (device_id, position)
);

create table public.box_settings (
    device_id uuid primary key references public.devices (id) on delete cascade,
    max_volume smallint not null default 70 check (
        max_volume between 30 and 100
    ),
    spoken_hints boolean not null default true,
    quiet_hours boolean not null default true,
    quiet_from smallint not null default 1320 check (
        quiet_from between 0 and 1439
    ),
    quiet_to smallint not null default 480 check (quiet_to between 0 and 1439),
    playback_order public.playback_order not null default 'in_order',
    missed_policy public.missed_policy not null default 'skip',
    messages_first boolean not null default true,
    tidy_played boolean not null default false,
    auto_updates boolean not null default true,
    updated_at timestamptz not null default now()
);

-- ------------------------------------------------- people & permissions --
create table public.role_permissions (
    family_id uuid not null references public.families (id) on delete cascade,
    role public.member_role not null,
    action public.permission_action not null,
    allowed boolean not null,
    primary key (family_id, role, action)
);

create table public.invitations (
    id uuid primary key default gen_random_uuid(),
    family_id uuid not null references public.families (id) on delete cascade,
    email text not null check (email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$'),
    role public.member_role not null,
    device_ids uuid[] not null default '{}',
    invited_by uuid not null default auth.uid() references auth.users (id),
    token uuid not null unique default gen_random_uuid(),
    created_at timestamptz not null default now(),
    accepted_at timestamptz
);

create unique index invitations_open_email_idx on public.invitations (
    family_id, lower(email)
)
where
accepted_at is null;

-- Audit trail of what the box reports (heartbeats, plays, card reads).
create table public.device_events (
    id bigint generated always as identity primary key,
    device_id uuid not null references public.devices (id) on delete cascade,
    kind text not null,
    payload jsonb not null default '{}',
    created_at timestamptz not null default now()
);

create index device_events_device_idx on public.device_events (
    device_id, created_at desc
);

-- ------------------------------------------------------------- triggers --
create function public.touch_updated_at() returns trigger language plpgsql as $$
begin
  new.updated_at := now();
  return new;
end $$;

create trigger routines_touch before update on public.routines
for each row execute function public.touch_updated_at();

create trigger box_settings_touch before update on public.box_settings
for each row execute function public.touch_updated_at();
