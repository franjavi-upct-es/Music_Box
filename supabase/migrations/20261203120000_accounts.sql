-- Music Box · 8 · Accounts: one profile row per login
--
-- Signing up with email + password creates the login in auth.users (Supabase
-- Auth keeps the password there as a bcrypt hash, never in plain text). This
-- trigger gives every login its own row in public.accounts straight away, so
-- the person's profile exists before they create or join a family. Families
-- link back to the same id through members.user_id.
--
--   auth.users (email, password hash)
--     └─ public.accounts (display name, email)        ← this migration
--     └─ public.members (family, role) → families → elderly_profiles

create table public.accounts (
    user_id uuid primary key references auth.users (id) on delete cascade,
    email text not null,
    display_name text not null default '',
    created_at timestamptz not null default now()
);

comment on table public.accounts is
'Profile of each login (one row per auth.users row, created by trigger).';

-- -------------------------------------------------------------- trigger --
-- Runs as the table owner: the person signing up has no session yet.
create function public.account_from_auth_user() returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  insert into public.accounts (user_id, email, display_name)
  values (
    new.id,
    coalesce(new.email, ''),
    coalesce(
      nullif(trim(new.raw_user_meta_data ->> 'display_name'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'full_name'), ''),
      nullif(trim(new.raw_user_meta_data ->> 'name'), ''),
      split_part(coalesce(new.email, ''), '@', 1)
    )
  )
  on conflict (user_id) do update set email = excluded.email;
  return new;
end;
$$;

create trigger accounts_on_signup after insert or update of email on auth.users
for each row execute function public.account_from_auth_user();

-- Logins created before this migration.
insert into public.accounts (user_id, email, display_name, created_at)
select
    u.id,
    coalesce(u.email, ''),
    coalesce(
        nullif(trim(u.raw_user_meta_data ->> 'display_name'), ''),
        split_part(coalesce(u.email, ''), '@', 1)
    ),
    coalesce(u.created_at, now())
from auth.users u
on conflict (user_id) do nothing;

-- ------------------------------------------------------------ security --
alter table public.accounts enable row level security;

create policy accounts_read_own on public.accounts for
select using (user_id = (select auth.uid()));

create policy accounts_rename_own on public.accounts for
update using (user_id = (select auth.uid()))
with
check (user_id = (select auth.uid()));

-- Rows come only from the trigger; people may change their display name.
revoke all on public.accounts from anon, authenticated;

grant select on public.accounts to authenticated;

grant update (display_name) on public.accounts to authenticated;

revoke
execute on function public.account_from_auth_user()
from public, anon, authenticated;
