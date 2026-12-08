-- ============================================================
--  OTOMATİK RANDEVU HATIRLATMASI (1 saat önce)
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Sunucu gerekmez: Supabase kendi içinden SMS gönderir.
--  NOT: Bir SMS sağlayıcı hesabı gerekir (Netgsm / İletimerkezi).
-- ============================================================

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- 1) Randevuya hatırlatma damgası
alter table public.appointments add column if not exists reminder_sent_at timestamptz;
alter table public.appointments add column if not exists reminder_status  text;

-- 2) SMS ayarları (tek satır)
create table if not exists public.sms_settings (
  id             int primary key default 1,
  enabled        boolean not null default false,
  provider       text    not null default 'netgsm',   -- netgsm | iletimerkezi
  username       text    default '',                  -- Netgsm kullanıcı kodu
  password       text    default '',                  -- Netgsm API şifresi
  msgheader      text    default '',                  -- onaylı başlık (ör. RASITBASAR)
  im_key         text    default '',                  -- İletimerkezi API key
  im_hash        text    default '',                  -- İletimerkezi hash
  sender         text    default '',
  minutes_before int     not null default 60,         -- kaç dakika önce
  template       text    not null default 'Sayin {ad}, {tarih} saat {saat} randevunuzu hatirlatiriz. Rasit Basar Hair Designer',
  constraint sms_settings_single check (id = 1)
);
alter table public.sms_settings enable row level security;
insert into public.sms_settings (id) values (1) on conflict (id) do nothing;

-- 3) Türkçe karakterleri SMS için sadeleştir + URL/JSON güvenliği
create or replace function public.sms_plain(t text)
returns text language sql immutable as $$
  select translate(coalesce(t,''), 'çğıöşüÇĞİÖŞÜâîû', 'cgiosuCGIOSUaiu');
$$;

-- 4) Gönderim: vadesi gelenleri bul ve sağlayıcıya ilet
create or replace function public.send_due_reminders()
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  s        public.sms_settings;
  r        record;
  v_when   timestamptz;
  v_now    timestamptz := now();
  v_msg    text;
  v_phone  text;
  v_sent   int := 0;
  v_url    text;
  v_body   text;
  v_head   jsonb;
begin
  select * into s from public.sms_settings where id = 1;
  if s is null or not s.enabled then
    return 0;
  end if;

  for r in
    select a.*
    from public.appointments a
    where a.reminder_sent_at is null
      and a.status in ('pending','confirmed')
      and a.date is not null and a.time <> ''
      -- randevu anı (Türkiye saati)
      and ((a.date::text || ' ' || a.time)::timestamp at time zone 'Europe/Istanbul')
            between v_now + make_interval(mins => s.minutes_before - 6)
                and v_now + make_interval(mins => s.minutes_before + 6)
    order by a.date, a.time
    limit 50
  loop
    v_when  := ((r.date::text || ' ' || r.time)::timestamp at time zone 'Europe/Istanbul');
    v_phone := regexp_replace(coalesce(r.phone,''), '\D', '', 'g');
    if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
    if length(v_phone) < 11 then
      update public.appointments set reminder_status = 'telefon-gecersiz' where id = r.id;
      continue;
    end if;

    v_msg := replace(replace(replace(
               public.sms_plain(s.template),
               '{ad}',   coalesce(r.name,'')),
               '{tarih}', to_char(v_when, 'DD.MM.YYYY')),
               '{saat}',  to_char(v_when, 'HH24:MI'));

    if s.provider = 'netgsm' then
      v_url  := 'https://api.netgsm.com.tr/sms/send/get';
      v_body := 'usercode=' || public.urlenc(s.username) ||
                '&password=' || public.urlenc(s.password) ||
                '&gsmno='   || v_phone ||
                '&message=' || public.urlenc(v_msg) ||
                '&msgheader=' || public.urlenc(s.msgheader) ||
                '&dil=TR';
      v_head := jsonb_build_object('Content-Type','application/x-www-form-urlencoded');
      perform net.http_post(url := v_url, body := v_body, headers := v_head, timeout_milliseconds := 12000);

    elsif s.provider = 'iletimerkezi' then
      v_url := 'https://api.iletimerkezi.com/v1/send-sms/json';
      v_head := jsonb_build_object('Content-Type','application/json');
      v_body := jsonb_build_object(
        'request', jsonb_build_object(
          'authentication', jsonb_build_object('key', s.im_key, 'hash', s.im_hash),
          'order', jsonb_build_object(
            'sender', s.sender,
            'message', jsonb_build_object(
              'text', v_msg,
              'receivers', jsonb_build_object('number', jsonb_build_array(v_phone))
            )
          )
        )
      )::text;
      perform net.http_post(url := v_url, body := v_body, headers := v_head, timeout_milliseconds := 12000);
    else
      return v_sent;
    end if;

    update public.appointments
       set reminder_sent_at = now(), reminder_status = 'gonderildi'
     where id = r.id;
    v_sent := v_sent + 1;
  end loop;

  return v_sent;
end;
$$;

-- 5) URL encode yardımcısı (küçük, yeterli)
create or replace function public.urlenc(t text)
returns text language sql immutable as $$
  select replace(replace(replace(replace(replace(replace(replace(
         coalesce(t,''),
         '%','%25'), ' ','%20'), '&','%26'), '+','%2B'), '#','%23'), '?','%3F'), '=','%3D');
$$;

-- 6) Panelden ayar yazma/okuma (owner_key ile)
create or replace function public.owner_sms_get(p_key text)
returns public.sms_settings
language plpgsql security definer set search_path = public as $$
declare s public.sms_settings;
begin
  if p_key is null or p_key <> (select v from public.config where k='owner_key') then
    raise exception 'yetkisiz' using errcode='28000';
  end if;
  select * into s from public.sms_settings where id = 1;
  return s;
end; $$;

create or replace function public.owner_sms_set(p_key text, p_data jsonb)
returns boolean
language plpgsql security definer set search_path = public as $$
begin
  if p_key is null or p_key <> (select v from public.config where k='owner_key') then
    raise exception 'yetkisiz' using errcode='28000';
  end if;
  update public.sms_settings set
    enabled        = coalesce((p_data->>'enabled')::boolean, enabled),
    provider       = coalesce(p_data->>'provider', provider),
    username       = coalesce(p_data->>'username', username),
    password       = coalesce(p_data->>'password', password),
    msgheader      = coalesce(p_data->>'msgheader', msgheader),
    im_key         = coalesce(p_data->>'im_key', im_key),
    im_hash        = coalesce(p_data->>'im_hash', im_hash),
    sender         = coalesce(p_data->>'sender', sender),
    minutes_before = coalesce((p_data->>'minutes_before')::int, minutes_before),
    template       = coalesce(p_data->>'template', template)
  where id = 1;
  return found;
end; $$;

grant execute on function public.owner_sms_get(text) to anon, authenticated;
grant execute on function public.owner_sms_set(text, jsonb) to anon, authenticated;

-- 7) Test: kendine hemen bir SMS gönder (numarayı değiştir)
create or replace function public.sms_test(p_phone text)
returns text language plpgsql security definer set search_path = public as $$
declare s public.sms_settings; v_phone text; v_msg text; v_body text;
begin
  select * into s from public.sms_settings where id = 1;
  v_phone := regexp_replace(p_phone, '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  v_msg := 'Test: randevu hatirlatma mesaji. Rasit Basar Hair Designer';
  if s.provider = 'netgsm' then
    v_body := 'usercode=' || public.urlenc(s.username) || '&password=' || public.urlenc(s.password) ||
              '&gsmno=' || v_phone || '&message=' || public.urlenc(v_msg) ||
              '&msgheader=' || public.urlenc(s.msgheader) || '&dil=TR';
    perform net.http_post(url:='https://api.netgsm.com.tr/sms/send/get', body:=v_body,
      headers:=jsonb_build_object('Content-Type','application/x-www-form-urlencoded'));
    return 'Netgsm test istegi gonderildi: ' || v_phone;
  elsif s.provider = 'iletimerkezi' then
    perform net.http_post(url:='https://api.iletimerkezi.com/v1/send-sms/json',
      body:=jsonb_build_object('request', jsonb_build_object(
        'authentication', jsonb_build_object('key', s.im_key, 'hash', s.im_hash),
        'order', jsonb_build_object('sender', s.sender,
          'message', jsonb_build_object('text', v_msg,
            'receivers', jsonb_build_object('number', jsonb_build_array(v_phone))))))::text,
      headers:=jsonb_build_object('Content-Type','application/json'));
    return 'Iletimerkezi test istegi gonderildi: ' || v_phone;
  end if;
  return 'Saglayici secili degil';
end; $$;
grant execute on function public.sms_test(text) to anon, authenticated;

-- 8) Zamanlayıcı: her 5 dakikada bir çalış
select cron.unschedule('randevu-sms-hatirlatma')
where exists (select 1 from cron.job where jobname = 'randevu-sms-hatirlatma');

select cron.schedule('randevu-sms-hatirlatma', '*/5 * * * *', $$select public.send_due_reminders();$$);

select 'HATIRLATMA KURULDU' as sonuc,
       (select count(*) from cron.job where jobname='randevu-sms-hatirlatma') as zamanlayici;
