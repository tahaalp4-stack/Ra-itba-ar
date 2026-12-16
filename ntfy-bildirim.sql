-- ============================================================
--  RANDEVU BİLDİRİMİ (ntfy) — SUNUCU TARAFINDAN (sade sürüm)
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
create extension if not exists pg_net;

alter table public.appointments add column if not exists push_sent_at timestamptz;

insert into public.config (k, v) values ('ntfy_topic', 'rasitbasar-642518e4')
  on conflict (k) do update set v = excluded.v;
insert into public.config (k, v) values ('panel_url', 'https://rasitbasarhairdesigner.netlify.app/panel.html')
  on conflict (k) do nothing;

drop function if exists public.notify_booking(text, text, date, text, text, text);
drop function if exists public.notify_booking(text, text, date, text);
drop function if exists public.notify_booking(text, text, date, text, text);

create or replace function public.notify_booking(p_name text, p_phone text, p_date date, p_time text, p_service text, p_note text)
returns text language plpgsql security definer set search_path = public as $fn$
declare
  v_topic text;
  v_msg text;
begin
  select v into v_topic from public.config where k = 'ntfy_topic';
  v_msg := 'Yeni randevu talebi' || chr(10) || 'Ad Soyad: ' || p_name || chr(10) || 'Telefon: ' || p_phone || chr(10) || 'Tarih: ' || to_char(p_date, 'DD.MM.YYYY') || chr(10) || 'Saat: ' || p_time || chr(10) || 'Hizmet: ' || p_service;
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object('topic', v_topic, 'message', v_msg, 'title', 'Yeni randevu talebi', 'priority', 4),
    headers := jsonb_build_object('Content-Type', 'application/json')
  );
  return 'gonderildi';
end;
$fn$;

grant execute on function public.notify_booking(text, text, date, text, text, text) to anon, authenticated;

select 'BİLDİRİM KURULDU' as sonuc, (select v from public.config where k = 'ntfy_topic') as konu;
