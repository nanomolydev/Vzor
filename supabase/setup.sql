-- Vzor: everything a personal Supabase project needs for accounts and sync.
-- Supabase → SQL Editor → paste this file → Run. Safe to run again.

create table if not exists public.user_data (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  data       jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

alter table public.user_data enable row level security;

-- Each account sees and changes only its own row.
drop policy if exists "own row: read" on public.user_data;
create policy "own row: read" on public.user_data
  for select to authenticated using (user_id = auth.uid());

drop policy if exists "own row: insert" on public.user_data;
create policy "own row: insert" on public.user_data
  for insert to authenticated with check (user_id = auth.uid());

drop policy if exists "own row: update" on public.user_data;
create policy "own row: update" on public.user_data
  for update to authenticated using (user_id = auth.uid()) with check (user_id = auth.uid());

drop policy if exists "own row: delete" on public.user_data;
create policy "own row: delete" on public.user_data
  for delete to authenticated using (user_id = auth.uid());

revoke all on public.user_data from anon;
grant select, insert, update, delete on public.user_data to authenticated;

-- A library is a few hundred KB at most; this stops one account from filling the database.
alter table public.user_data drop constraint if exists user_data_size;
alter table public.user_data add constraint user_data_size check (octet_length(data::text) <= 5000000);
