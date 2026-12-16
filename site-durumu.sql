-- ============================================================
--  SİTE AÇIK / KAPALI (randevu alımını durdurma)
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
insert into public.config (k, v) values ('site_open', 'true')
  on conflict (k) do nothing;

create or replace function public.site_status()
returns boolean language sql security definer set search_path = public as $fn$
  select coalesce((select v from public.config where k = 'site_open'), 'true') = 'true';
$fn$;
grant execute on function public.site_status() to anon, authenticated;

create or replace function public.owner_site_set(p_key text, p_open boolean)
returns boolean language plpgsql security definer set search_path = public as $fn$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  insert into public.config (k, v)
  values ('site_open', case when p_open then 'true' else 'false' end)
  on conflict (k) do update set v = excluded.v;
  return p_open;
end;
$fn$;
grant execute on function public.owner_site_set(text, boolean) to anon, authenticated;

select 'SITE DURUMU KURULDU' as sonuc,
       (select v from public.config where k = 'site_open') as durum;
