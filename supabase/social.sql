-- Vzor: profiles (nick and picture others see) and comments under titles.
-- Supabase → SQL Editor → paste this file → Run. Safe to run again.

-- Profiles ------------------------------------------------------------------------------------

-- avatar: '' (letters of the nick), 'p:<icon>:<color>' (one of the app's pictures) or
-- 'photo:<n>' (avatars/<user id>.png in Storage, n changes with every new photo).
create table if not exists public.profiles (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  nick       text not null default '' check (char_length(nick) <= 32),
  avatar     text not null default '' check (avatar ~ '^(|p:[0-9]{1,2}:[0-9]{1,2}|photo:[0-9]{1,13})$'),
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;

drop policy if exists "profiles: anyone reads" on public.profiles;
create policy "profiles: anyone reads" on public.profiles for select to anon, authenticated using (true);
drop policy if exists "profiles: own insert" on public.profiles;
create policy "profiles: own insert" on public.profiles for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "profiles: own update" on public.profiles;
create policy "profiles: own update" on public.profiles for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());

revoke all on public.profiles from anon, authenticated;
grant select on public.profiles to anon, authenticated;
-- user_id in update too: an upsert sets every column it sends (the policy keeps it your own).
grant insert (user_id, nick, avatar, updated_at), update (user_id, nick, avatar, updated_at) on public.profiles to authenticated;

-- Pictures: public to look at, each account writes only its own file.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('avatars', 'avatars', true, 200000, array['image/png', 'image/jpeg'])
on conflict (id) do update set public = true, file_size_limit = 200000, allowed_mime_types = array['image/png', 'image/jpeg'];

drop policy if exists "avatars: own read" on storage.objects;
create policy "avatars: own read" on storage.objects for select to authenticated
  using (bucket_id = 'avatars' and name = auth.uid()::text || '.png');
drop policy if exists "avatars: own insert" on storage.objects;
create policy "avatars: own insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'avatars' and name = auth.uid()::text || '.png');
drop policy if exists "avatars: own update" on storage.objects;
create policy "avatars: own update" on storage.objects for update to authenticated
  using (bucket_id = 'avatars' and name = auth.uid()::text || '.png');
drop policy if exists "avatars: own delete" on storage.objects;
create policy "avatars: own delete" on storage.objects for delete to authenticated
  using (bucket_id = 'avatars' and name = auth.uid()::text || '.png');

-- Comments ------------------------------------------------------------------------------------

-- media: the title on its site, like 'kinogo:43309' (the number in the page address), so a new
-- site address keeps the comments. season/episode: where the author was, when it's a series.
create table if not exists public.comments (
  id            bigint generated always as identity primary key,
  media         text not null check (media ~ '^[a-z]{2,12}:[0-9]{1,10}$'),
  user_id       uuid not null default auth.uid() references auth.users (id) on delete cascade,
  body          text not null check (char_length(btrim(body)) between 1 and 1000),
  spoiler       boolean not null default false,
  season        int check (season between 0 and 999),
  episode       int check (episode between 0 and 9999),
  spoiler_votes int not null default 0,
  abuse_votes   int not null default 0,
  created_at    timestamptz not null default now()
);
create index if not exists comments_media on public.comments (media, id desc);
create index if not exists comments_user on public.comments (user_id, created_at desc);

alter table public.comments enable row level security;

drop policy if exists "comments: anyone reads" on public.comments;
create policy "comments: anyone reads" on public.comments for select to anon, authenticated using (true);
drop policy if exists "comments: own insert" on public.comments;
create policy "comments: own insert" on public.comments for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "comments: own delete" on public.comments;
create policy "comments: own delete" on public.comments for delete to authenticated using (user_id = auth.uid());

revoke all on public.comments from anon, authenticated;
grant select on public.comments to anon, authenticated;
grant insert (media, body, spoiler, season, episode) on public.comments to authenticated;
grant delete on public.comments to authenticated;

-- Against floods: 3 a minute and 100 a day per account; the counters start at zero.
create or replace function public.comments_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.user_id := auth.uid();
  new.spoiler_votes := 0;
  new.abuse_votes := 0;
  new.created_at := now();
  new.body := btrim(new.body);
  if new.user_id is null then
    raise exception 'Войди в аккаунт, чтобы писать комментарии';
  end if;
  if (select count(*) from public.comments where user_id = new.user_id and created_at > now() - interval '1 minute') >= 3 then
    raise exception 'Слишком часто: подожди минуту';
  end if;
  if (select count(*) from public.comments where user_id = new.user_id and created_at > now() - interval '1 day') >= 100 then
    raise exception 'На сегодня хватит: не больше 100 комментариев в день';
  end if;
  return new;
end $$;
drop trigger if exists comments_before_insert on public.comments;
create trigger comments_before_insert before insert on public.comments
  for each row execute function public.comments_before_insert();

-- Marks from other viewers: "this is a spoiler" or "this is abuse". Two spoiler marks blur a
-- comment for everyone; three abuse marks hide it behind a tap.
create table if not exists public.comment_flags (
  comment_id bigint not null references public.comments (id) on delete cascade,
  user_id    uuid not null default auth.uid() references auth.users (id) on delete cascade,
  kind       text not null check (kind in ('spoiler', 'abuse')),
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id, kind)
);
create index if not exists comment_flags_user on public.comment_flags (user_id, created_at desc);

alter table public.comment_flags enable row level security;

drop policy if exists "flags: own read" on public.comment_flags;
create policy "flags: own read" on public.comment_flags for select to authenticated using (user_id = auth.uid());
drop policy if exists "flags: own insert" on public.comment_flags;
create policy "flags: own insert" on public.comment_flags for insert to authenticated with check (user_id = auth.uid());
drop policy if exists "flags: own delete" on public.comment_flags;
create policy "flags: own delete" on public.comment_flags for delete to authenticated using (user_id = auth.uid());

revoke all on public.comment_flags from anon, authenticated;
grant select, delete on public.comment_flags to authenticated;
-- Guests read the page too; with no policy for them they see none of the marks.
grant select on public.comment_flags to anon;
grant insert (comment_id, kind) on public.comment_flags to authenticated;

create or replace function public.comment_flags_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  new.user_id := auth.uid();
  new.created_at := now();
  if exists (select 1 from public.comments where id = new.comment_id and user_id = new.user_id) then
    raise exception 'Свой комментарий отметить нельзя';
  end if;
  if (select count(*) from public.comment_flags where user_id = new.user_id and created_at > now() - interval '1 hour') >= 30 then
    raise exception 'Слишком много отметок: попробуй через час';
  end if;
  return new;
end $$;
drop trigger if exists comment_flags_before_insert on public.comment_flags;
create trigger comment_flags_before_insert before insert on public.comment_flags
  for each row execute function public.comment_flags_before_insert();

-- Keeps the counters on the comment in step with the marks.
create or replace function public.comment_flags_count() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  c bigint := coalesce(new.comment_id, old.comment_id);
begin
  update public.comments set
    spoiler_votes = (select count(*) from public.comment_flags where comment_id = c and kind = 'spoiler'),
    abuse_votes   = (select count(*) from public.comment_flags where comment_id = c and kind = 'abuse')
  where id = c;
  return null;
end $$;
drop trigger if exists comment_flags_count on public.comment_flags;
create trigger comment_flags_count after insert or delete on public.comment_flags
  for each row execute function public.comment_flags_count();

-- One page of a title's comments, newest first, with the authors' nicks and pictures and what
-- this viewer marked. before: the last id of the previous page.
create or replace function public.comments_page(p_media text, p_before bigint default null, p_limit int default 20)
returns jsonb language sql stable set search_path = public as $$
  select jsonb_build_object(
    'total', (select count(*) from public.comments where media = p_media),
    'items', coalesce(jsonb_agg(row order by (row->>'id')::bigint desc), '[]'::jsonb))
  from (
    select jsonb_build_object(
      'id', c.id, 'user', c.user_id, 'body', c.body, 'spoiler', c.spoiler,
      'season', c.season, 'episode', c.episode,
      'spoiler_votes', c.spoiler_votes, 'abuse_votes', c.abuse_votes,
      'created', extract(epoch from c.created_at)::bigint,
      'nick', coalesce(p.nick, ''), 'avatar', coalesce(p.avatar, ''),
      'mine', c.user_id = auth.uid(),
      'flags', coalesce((select jsonb_agg(f.kind) from public.comment_flags f
                         where f.comment_id = c.id and f.user_id = auth.uid()), '[]'::jsonb)) as row
    from public.comments c
    left join public.profiles p on p.user_id = c.user_id
    where c.media = p_media and (p_before is null or c.id < p_before)
    order by c.id desc
    limit least(greatest(p_limit, 1), 50)
  ) page;
$$;
grant execute on function public.comments_page(text, bigint, int) to anon, authenticated;
