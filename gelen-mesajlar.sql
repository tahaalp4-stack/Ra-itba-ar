-- ============================================================
--  GELEN WHATSAPP MESAJLARI + CEVAP YAZMA
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
create table if not exists public.wa_messages (
  id uuid primary key default gen_random_uuid(),
  created_at timestamptz not null default now(),
  phone text not null,
  name text default '',
  text text not null default '',
  direction text not null default 'in'
);
alter table public.wa_messages enable row level security;

-- webhook gelen mesajı buradan yazar (anon)
create or replace function public.wa_inbound(p_phone text, p_name text, p_text text)
returns void language plpgsql security definer set search_path = public as $fn$
begin
  insert into public.wa_messages (phone, name, text, direction)
  values (p_phone, coalesce(p_name,''), coalesce(p_text,''), 'in');
end;
$fn$;
grant execute on function public.wa_inbound(text, text, text) to anon, authenticated;

-- panel okur
create or replace function public.owner_messages(p_key text)
returns setof public.wa_messages language plpgsql security definer set search_path = public as $fn$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  return query select * from public.wa_messages order by created_at desc limit 500;
end;
$fn$;
grant execute on function public.owner_messages(text) to anon, authenticated;

-- panelden cevap yaz (24 saat penceresi içinde serbest metin)
create or replace function public.owner_wa_reply(p_key text, p_phone text, p_text text)
returns text language plpgsql security definer set search_path = public as $fn$
declare s public.wa_settings; v_phone text; v_body jsonb;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  select * into s from public.wa_settings where id = 1;
  if s is null or coalesce(s.token,'') = '' then return 'kapali'; end if;
  v_phone := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  v_body := jsonb_build_object('messaging_product','whatsapp','to',v_phone,'type','text','text', coalesce(p_text,''));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || s.phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization','Bearer ' || s.token,'Content-Type','application/json'));
  insert into public.wa_messages (phone, name, text, direction) values (p_phone, '', p_text, 'out');
  return 'gonderildi';
end;
$fn$;
grant execute on function public.owner_wa_reply(text, text, text) to anon, authenticated;

notify pgrst, 'reload schema';
select 'GELEN MESAJLAR KURULDU' as sonuc;
