-- Lets Claude read feedback (with the logs the app attaches) without the dashboard.
-- Run once in Supabase → SQL Editor. Works only with the secret token kept on Emil's Mac in
-- ~/.config/vzor/feedback_token; the database stores just its SHA-256.

create extension if not exists pgcrypto;

create or replace function public.feedback_read(token text, since_id bigint default 0, max_rows int default 5)
returns setof public.feedback
language plpgsql
security definer
set search_path = public
as $$
begin
  if encode(extensions.digest(token, 'sha256'), 'hex') <> '8582ba9f1fceb82bff6078c6422638ea51d03ddd2c21fcb4be040d0228f15376' then
    raise exception 'forbidden';
  end if;
  return query select * from feedback where id > since_id order by id desc limit least(max_rows, 20);
end;
$$;

revoke all on function public.feedback_read(text, bigint, int) from public;
grant execute on function public.feedback_read(text, bigint, int) to anon, authenticated;
