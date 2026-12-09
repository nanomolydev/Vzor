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

  -- No limit per device or account (Emil sends report after report while testing, 9.12: the
  -- 10 per 10 minutes and 50 a day stopped him). Only a fuse against a flood from everywhere.
  select count(*) into n from feedback where created_at > now() - interval '1 day';
  if n >= 2000 then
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
