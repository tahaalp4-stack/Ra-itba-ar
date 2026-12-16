-- ============================================================
--  RANDEVU BİLDİRİMİ (ntfy) — SUNUCU TARAFINDAN
--  Tarayıcıya bağımlı değil: Supabase kendisi ntfy'ye gönderir.
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================

create extension if not exists pg_net;

alter table public.appointments add column if not exists push_sent_at timestamptz;

-- 1) Ayarlar (config tablosunda)
insert into public.config (k, v) values ('ntfy_topic', 'rasitbasar-642518e4')
  on conflict (k) do update set v = excluded.v;
insert into public.config (k, v) values ('panel_url', 'https://rasitbasarhairdesigner.netlify.app/panel.html')
  on conflict (k) do nothing;

-- 2) Bildirim gönder (site çağırır)
create or replace function public.notify_booking(
  p_name text, p_phone text, p_date date, p_time text,
  p_service text default '', p_note text default ''
)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_topic text;
  v_panel text;
  v_phone text;
  v_msg   text;
begin
  select v into v_topic from public.config where k = 'ntfy_topic';
  if coalesce(v_topic,'') = '' then
    return 'kapali: konu tanimli degil';
  end if;
  select v into v_panel from public.config where k = 'panel_url';

  -- aynı randevuya ikinci kez bildirim atma
  if exists (
    select 1 from public.appointments a
    where a.phone = p_phone and a.date = p_date and a.time = p_time
      and a.push_sent_at is not null
  ) then
    return 'zaten gonderildi';
  end if;

  v_phone := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
  if length(v_phone) = 10 and left(v_phone,1) = '5' then v_phone := '0' || v_phone; end if;

  v_msg := concat_ws(E'\n',
    'Yeni randevu talebi',
    'Ad Soyad: ' || coalesce(p_name,''),
    'Telefon: ' || v_phone,
    'Tarih: ' || to_char(p_date, 'DD.MM.YYYY'),
    'Saat: ' || coalesce(p_time,''),
    'Hizmet: ' || coalesce(p_service,''),
    case when coalesce(btrim(p_note),'') <> '' then 'Not: ' || p_note else null end
  );

  perform net.http_post(
    url  := 'https://ntfy.sh',
    body := jsonb_build_object(
      'topic',    v_topic,
      'message',  v_msg,
      'title',    'Yeni randevu talebi',
      'priority', 4,
      'tags',     jsonb_build_array('calendar','barber'),
      'click',    coalesce(v_panel,'')
    ),
    headers := jsonb_build_object('Content-Type','application/json'),
    timeout_milliseconds := 12000
  );

  update public.appointments
     set push_sent_at = now()
   where phone = p_phone and date = p_date and time = p_time;

  return 'gonderildi';
end;
$$;

grant execute on function public.notify_booking(text, text, date, text, text, text) to anon, authenticated;

select 'BİLDİRİM KURULDU' as sonuc,
       (select v from public.config where k = 'ntfy_topic') as konu;
