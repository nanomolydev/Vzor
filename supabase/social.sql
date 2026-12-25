-- Vzor: profiles (nick and picture others see) and comments under titles.
-- Supabase → SQL Editor → paste this file → Run. Safe to run again.

-- Profiles ------------------------------------------------------------------------------------

-- avatar: '' (letters of the nick), 'l:<color>' (letters on a chosen colour), 'p:<icon>:<color>'
-- (one of the app's pictures) or 'photo:<n>' (avatars/<user id>.png in Storage, n changes with
-- every new photo).
create table if not exists public.profiles (
  user_id    uuid primary key references auth.users (id) on delete cascade,
  nick       text not null default '' check (char_length(nick) <= 32),
  avatar     text not null default '',
  updated_at timestamptz not null default now()
);
alter table public.profiles drop constraint if exists profiles_avatar_check;
alter table public.profiles add constraint profiles_avatar_check
  check (avatar ~ '^(|l:[0-9]{1,2}|p:[0-9]{1,2}:[0-9]{1,2}|photo:[0-9]{1,13})$');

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
-- parent_id: the comment this one answers (always a top-level one: answers to answers go to the
-- same thread). replies and reactions ({"👍": 3, ...}) are kept by the server.
alter table public.comments add column if not exists parent_id bigint references public.comments (id) on delete cascade;
alter table public.comments add column if not exists replies int not null default 0;
alter table public.comments add column if not exists reactions jsonb not null default '{}'::jsonb;
create index if not exists comments_media on public.comments (media, id desc);
create index if not exists comments_parent on public.comments (parent_id, id) where parent_id is not null;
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
grant insert (media, body, spoiler, season, episode, parent_id) on public.comments to authenticated;

-- Words and phrases of ads, scams and porn sites; checked on every new comment (regular
-- expressions, any case). Not readable from the app; add rows here to block more.
create table if not exists public.comment_stopwords (pattern text primary key);
alter table public.comment_stopwords enable row level security;
revoke all on public.comment_stopwords from anon, authenticated;
insert into public.comment_stopwords (pattern) values
  ('pornhub'), ('порнхаб'), ('xvideos'), ('xhamster'), ('onlyfans'), ('онлифанс'), ('вебкам'), ('webcam'),
  ('эскорт'), ('интим[- ]*услуг'), ('секс[- ]*знакомств'), ('знакомств[а-я]* для взрослых'),
  ('проститутк'), ('шлюх'),
  ('онлайн[- ]*казино'), ('казино (вулкан|азино|онлайн)'), ('(^|[^а-яё])азино'), ('(^|[^a-z])azino'), ('1xbet'), ('1хбет'),
  ('букмекер'), ('ставк[аиуе] на спорт'), ('промокод'), ('фрибет'),
  ('заработ[а-я]* (в интернете|онлайн|без вложений|в телеграм)'), ('пассивн[а-я]* доход'),
  ('криптовалют'), ('инвестиц[а-я]* от'), ('раскрутк[а-я]* (канал|аккаунт)'),
  ('подпис[а-я]* на (мой|наш) (канал|тг|телеграм|ютуб|паблик)'), ('пиши(те)? (мне )?в (лс|личку|тг|телеграм|вк)'),
  ('(тг|телеграм|telegram)[- ]*канал'), ('наркот'), ('закладк'), ('кладмен'), ('мефедрон'), ('гашиш'),
  ('(\+7|8)[ (-]*9[0-9]{2}[ )-]*[0-9]{3}[ -]*[0-9]{2}[ -]*[0-9]{2}')
on conflict do nothing;
delete from public.comment_stopwords where pattern in ('азино', 'azino');

-- Any link, also written around the filter ("site . ru", "site точка ру", t.me/...).
create or replace function public.comment_has_link(b text) returns boolean language sql immutable as $$
  select b ~* '(https?://|www\.|t\.me/|telegram\.me|wa\.me|vk\.(com|cc|me)/|bit\.ly|clck\.ru|[a-zа-яё0-9-]{2,}[ ]*(\.|\(dot\)|\[dot\]|[ ]точка[ ])[ ]*(ru|ру|рф|com|ком|net|org|su|io|me|cc|tv|xyz|top|online|site|club|shop|pro|info|biz|link|live|fun|app|store|vip|bet|casino|porn|sex|xxx|ly|gg|to|ws|ua|kz|by|uz)\M)'
$$;
grant delete on public.comments to authenticated;

-- Against floods: 3 a minute and 100 a day per account; the counters start at zero.
create or replace function public.comments_before_insert() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  parent_media text;
  root bigint;
begin
  new.user_id := auth.uid();
  new.spoiler_votes := 0;
  new.abuse_votes := 0;
  new.replies := 0;
  new.reactions := '{}'::jsonb;
  new.created_at := now();
  new.body := btrim(new.body);
  if new.user_id is null then
    raise exception 'Войди в аккаунт, чтобы писать комментарии';
  end if;
  if new.parent_id is not null then
    select media, coalesce(parent_id, id) into parent_media, root from public.comments where id = new.parent_id;
    if root is null then
      raise exception 'Комментарий, на который ты отвечаешь, удалён';
    end if;
    new.media := parent_media;
    new.parent_id := root;
  end if;
  if public.comment_has_link(new.body) then
    raise exception 'Ссылки в комментариях нельзя';
  end if;
  if exists (select 1 from public.comment_stopwords w where new.body ~* w.pattern) then
    raise exception 'Похоже на рекламу: такой комментарий не пропустим';
  end if;
  if exists (select 1 from public.comments where user_id = new.user_id and body = new.body
             and created_at > now() - interval '1 day') then
    raise exception 'Такой комментарий ты уже писал';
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

-- Keeps the number of answers on the thread's first comment.
create or replace function public.comments_count_replies() returns trigger
language plpgsql security definer set search_path = public as $$
declare
  p bigint := coalesce(new.parent_id, old.parent_id);
begin
  if p is not null then
    update public.comments set replies = (select count(*) from public.comments where parent_id = p) where id = p;
  end if;
  return null;
end $$;
drop trigger if exists comments_count_replies on public.comments;
create trigger comments_count_replies after insert or delete on public.comments
  for each row execute function public.comments_count_replies();

-- Reactions: one emoji per viewer per comment, changed or taken back through comment_react().
create table if not exists public.comment_reactions (
  comment_id bigint not null references public.comments (id) on delete cascade,
  user_id    uuid not null references auth.users (id) on delete cascade,
  emoji      text not null check (emoji in ('👍', '👎', '❤️', '😂', '😮', '😢', '🔥')),
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id)
);
create index if not exists comment_reactions_user on public.comment_reactions (user_id, created_at desc);
alter table public.comment_reactions enable row level security;
drop policy if exists "reactions: own read" on public.comment_reactions;
create policy "reactions: own read" on public.comment_reactions for select to authenticated using (user_id = auth.uid());
revoke all on public.comment_reactions from anon, authenticated;
grant select on public.comment_reactions to anon, authenticated;

-- p_emoji null or '': takes the reaction back. Returns the comment's new counts.
create or replace function public.comment_react(p_comment bigint, p_emoji text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  me uuid := auth.uid();
  r jsonb;
begin
  if me is null then
    raise exception 'Войди в аккаунт';
  end if;
  if not exists (select 1 from public.comments where id = p_comment) then
    raise exception 'Комментарий удалён';
  end if;
  if (select count(*) from public.comment_reactions where user_id = me and created_at > now() - interval '1 minute') >= 30 then
    raise exception 'Слишком часто: подожди минуту';
  end if;
  if coalesce(p_emoji, '') = '' then
    delete from public.comment_reactions where comment_id = p_comment and user_id = me;
  else
    insert into public.comment_reactions (comment_id, user_id, emoji) values (p_comment, me, p_emoji)
    on conflict (comment_id, user_id) do update set emoji = excluded.emoji, created_at = now();
  end if;
  update public.comments set reactions = coalesce(
    (select jsonb_object_agg(emoji, n) from
      (select emoji, count(*) n from public.comment_reactions where comment_id = p_comment group by emoji) x),
    '{}'::jsonb)
  where id = p_comment returning reactions into r;
  return r;
end $$;
revoke execute on function public.comment_react(bigint, text) from public, anon;
grant execute on function public.comment_react(bigint, text) to authenticated;

-- The stars (1-10) a comment's author gave the title, out of their synced library; null: none.
-- Runs with the owner's rights, for user_data is closed to others: asked by the comment's id, it
-- tells only the mark of someone who wrote under that very title.
create or replace function public.comment_stars(p_comment bigint) returns int
language sql stable security definer set search_path = public as $$
  select (e.value->>'stars')::int
  from public.comments c
  join public.user_data d on d.user_id = c.user_id
  cross join lateral jsonb_each(case when jsonb_typeof(d.data->'library') = 'object' then d.data->'library' else '{}'::jsonb end) e
  where c.id = p_comment and c.media ~ '^kinogo:[0-9]+$'
    and e.key like '%/' || split_part(c.media, ':', 2) || '-%'
    and jsonb_typeof(e.value->'stars') = 'number' and (e.value->>'stars') ~ '^([1-9]|10)$'
  limit 1
$$;
revoke execute on function public.comment_stars(bigint) from public;
grant execute on function public.comment_stars(bigint) to anon, authenticated;

-- One comment as the app shows it: the author's nick and picture, what this viewer marked and
-- reacted. A photo of an author whose comments were folded by complaints isn't shown.
create or replace function public.comment_json(c public.comments) returns jsonb
language sql stable set search_path = public as $$
  select jsonb_build_object(
    'id', c.id, 'user', c.user_id, 'body', c.body, 'spoiler', c.spoiler,
    'season', c.season, 'episode', c.episode, 'parent', c.parent_id,
    'spoiler_votes', c.spoiler_votes, 'abuse_votes', c.abuse_votes,
    'replies', c.replies, 'reactions', c.reactions,
    'created', extract(epoch from c.created_at)::bigint,
    'nick', coalesce(p.nick, ''),
    'avatar', case when p.avatar like 'photo:%' and exists
                     (select 1 from public.comments x where x.user_id = c.user_id and x.abuse_votes >= 3)
                   then '' else coalesce(p.avatar, '') end,
    'stars', public.comment_stars(c.id),
    'mine', c.user_id = auth.uid(),
    'my_reaction', (select r.emoji from public.comment_reactions r where r.comment_id = c.id and r.user_id = auth.uid()),
    'flags', coalesce((select jsonb_agg(f.kind) from public.comment_flags f
                       where f.comment_id = c.id and f.user_id = auth.uid()), '[]'::jsonb))
  from (select 1) one left join public.profiles p on p.user_id = c.user_id
$$;
grant execute on function public.comment_json(public.comments) to anon, authenticated;

-- One page of a title's comments (threads), newest first. total counts answers too.
-- before: the last id of the previous page.
create or replace function public.comments_page(p_media text, p_before bigint default null, p_limit int default 20)
returns jsonb language sql stable set search_path = public as $$
  select jsonb_build_object(
    'total', (select count(*) from public.comments where media = p_media),
    'items', coalesce((select jsonb_agg(public.comment_json(c) order by c.id desc) from (
      select * from public.comments
      where media = p_media and parent_id is null and (p_before is null or id < p_before)
      order by id desc limit least(greatest(p_limit, 1), 50)) c), '[]'::jsonb));
$$;
grant execute on function public.comments_page(text, bigint, int) to anon, authenticated;

-- Answers in a thread, oldest first. after: the last id already shown.
create or replace function public.comment_replies(p_parent bigint, p_after bigint default null, p_limit int default 20)
returns jsonb language sql stable set search_path = public as $$
  select coalesce((select jsonb_agg(public.comment_json(c) order by c.id) from (
    select * from public.comments
    where parent_id = p_parent and (p_after is null or id > p_after)
    order by id limit least(greatest(p_limit, 1), 50)) c), '[]'::jsonb);
$$;
grant execute on function public.comment_replies(bigint, bigint, int) to anon, authenticated;
