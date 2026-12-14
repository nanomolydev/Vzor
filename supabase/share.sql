-- Vzor: a public link to someone's "Моё" (lists and recently watched), shown by the site page
-- https://nanomolydev.github.io/Vzor/u/?c=CODE. Safe to run again.
-- The link is live: the page reads the same cloud row the app syncs. Deleting the row (in the app:
-- "Закрыть доступ") makes the link stop working.

create table if not exists public.shares (
  code       text primary key check (code ~ '^[A-Z0-9]{8}$'),
  user_id    uuid not null unique references auth.users (id) on delete cascade,
  name       text not null default '' check (length(name) <= 40),
  created_at timestamptz not null default now()
);

alter table public.shares enable row level security;
-- Rows stay behind the policies below; the role still needs the table rights themselves.
grant select, insert, update, delete on public.shares to authenticated;

drop policy if exists "own share: read" on public.shares;
create policy "own share: read" on public.shares
  for select to authenticated using (auth.uid() = user_id);
drop policy if exists "own share: insert" on public.shares;
create policy "own share: insert" on public.shares
  for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists "own share: update" on public.shares;
create policy "own share: update" on public.shares
  for update to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);
drop policy if exists "own share: delete" on public.shares;
create policy "own share: delete" on public.shares
  for delete to authenticated using (auth.uid() = user_id);

-- What the page may see: titles, years, posters, genres, ratings, status, episode and progress.
-- No e-mail, no links to the source site, no descriptions, no deletions.
create or replace function public.shared_library(share_code text)
returns jsonb
language sql
stable
security definer
set search_path = public
as $$
  select jsonb_build_object(
    'name', s.name,
    'updated', d.updated_at,
    'library', coalesce((
      select jsonb_agg(jsonb_build_object(
        'title', v->'media'->>'title',
        'year', v->'media'->>'year',
        'poster', coalesce(nullif(v->'media'->>'thumb', ''), v->'media'->>'poster'),
        'genre', v->'media'->>'genre',
        'kp', v->'media'->>'kp',
        'status', v->>'status',
        'kind', v->>'kind',
        'updated', v->'updated'
      ) order by (v->>'updated')::float8 desc nulls last)
      from jsonb_each(case when jsonb_typeof(d.data->'library') = 'object' then d.data->'library' else '{}'::jsonb end) as e(k, v)
    ), '[]'::jsonb),
    'history', coalesce((
      select jsonb_agg(h.x order by h.n)
      from (
        select jsonb_build_object(
          'title', v->'media'->>'title',
          'year', v->'media'->>'year',
          'poster', coalesce(nullif(v->'media'->>'thumb', ''), v->'media'->>'poster'),
          'season', v->'episode'->'season',
          'number', v->'episode'->>'number',
          'position', v->'position',
          'duration', v->'duration',
          'updated', v->'updated'
        ) as x, n
        from jsonb_array_elements(case when jsonb_typeof(d.data->'history') = 'array' then d.data->'history' else '[]'::jsonb end)
          with ordinality as a(v, n)
        order by n
        limit 40
      ) h
    ), '[]'::jsonb)
  )
  from public.shares s
  left join public.user_data d on d.user_id = s.user_id
  where s.code = upper(share_code);
$$;

revoke all on function public.shared_library(text) from public;
grant execute on function public.shared_library(text) to anon, authenticated;
