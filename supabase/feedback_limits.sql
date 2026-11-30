-- Limits for the feedback table, so one person can't flood it.
-- Run once in Supabase → SQL Editor, after feedback.sql.

-- Who sent it, as a hash of the IP address (the address itself is not stored).
alter table public.feedback add column if not exists client text;
create index if not exists feedback_client_idx on public.feedback (client, created_at desc);
create index if not exists feedback_user_idx on public.feedback (user_id, created_at desc);

create or replace function public.feedback_guard()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
declare
  h  json := coalesce(nullif(current_setting('request.headers', true), ''), '{}')::json;
  ip text := coalesce(h->>'cf-connecting-ip', nullif(split_part(h->>'x-forwarded-for', ',', 1), ''), h->>'x-real-ip', 'unknown');
  n  int;
begin
  new.client := md5(ip);
  new.status := 'new';
  new.created_at := now();

  -- Same device or network: 10 per 10 minutes, 50 per day.
  select count(*) into n from feedback where client = new.client and created_at > now() - interval '10 minutes';
  if n >= 10 then
    raise exception 'rate_limited' using hint = 'Слишком много сообщений подряд. Подожди несколько минут.';
  end if;
  select count(*) into n from feedback where client = new.client and created_at > now() - interval '1 day';
  if n >= 50 then
    raise exception 'rate_limited' using hint = 'Лимит сообщений на сегодня исчерпан. Попробуй завтра.';
  end if;

  -- Same account, from any network: 50 per day.
  if new.user_id is not null then
    select count(*) into n from feedback where user_id = new.user_id and created_at > now() - interval '1 day';
    if n >= 50 then
      raise exception 'rate_limited' using hint = 'Лимит сообщений на сегодня исчерпан. Попробуй завтра.';
    end if;
  end if;

  -- Everyone together: at most 300 per day, a fuse against a flood from many addresses.
  select count(*) into n from feedback where created_at > now() - interval '1 day';
  if n >= 300 then
    raise exception 'rate_limited' using hint = 'Сейчас приходит слишком много сообщений. Попробуй позже.';
  end if;

  return new;
end;
$$;

drop trigger if exists feedback_guard on public.feedback;
create trigger feedback_guard before insert on public.feedback
  for each row execute function public.feedback_guard();

-- Lets the service key (used to read reports outside the dashboard) see and update rows.
grant select, update, delete on public.feedback to service_role;
