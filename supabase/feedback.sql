-- Bug reports and ideas sent from the app (Профиль → Обратная связь).
-- Run once in Supabase → SQL Editor. The app can only add rows; reading is for the dashboard.

create table if not exists public.feedback (
  id          bigint generated always as identity primary key,
  created_at  timestamptz not null default now(),
  kind        text not null check (kind in ('bug', 'idea')),
  message     text not null check (char_length(message) between 3 and 5000),
  contact     text check (char_length(contact) <= 200),
  app_version text check (char_length(app_version) <= 40),
  platform    text check (char_length(platform) <= 200),
  user_id     uuid default auth.uid(),
  diagnostics text check (octet_length(diagnostics) <= 400000),
  status      text not null default 'new' check (status in ('new', 'seen', 'done', 'wontfix'))
);

alter table public.feedback enable row level security;

-- Anyone using the app may send; nobody can read, change or delete through the app's key.
drop policy if exists "app can send feedback" on public.feedback;
create policy "app can send feedback" on public.feedback
  for insert to anon, authenticated
  with check (status = 'new' and (user_id is null or user_id = auth.uid()));

revoke all on public.feedback from anon, authenticated;
grant insert (kind, message, contact, app_version, platform, diagnostics) on public.feedback to anon, authenticated;

create index if not exists feedback_created_idx on public.feedback (created_at desc);
