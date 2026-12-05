-- ============================================================
--  OTOMATİK WHATSAPP HATIRLATMA — TEST MODU
--  Supabase → SQL Editor → yapıştır → RUN
--  Token girilmediği sürece mesaj GÖNDERMEZ, sadece kaydeder (dry_run).
-- ============================================================

-- 1) randevuya hatırlatma alanları
alter table public.appointments add column if not exists reminder_sent_at timestamptz;
alter table public.appointments add column if not exists reminder_error text;

-- 2) gönderim kaydı (denetim + test çıktısı)
create table if not exists public.notifications (
  id             bigserial primary key,
  created_at     timestamptz not null default now(),
  appointment_id uuid,
  channel        text not null default 'whatsapp',
  status         text not null,          -- dry_run | queued | sent | failed
  to_phone       text,
  payload        jsonb,
  response       jsonb
);
alter table public.notifications enable row level security;   -- panelden görünmez

-- 3) hatırlatma turu: 60 dk sonraki randevuları bulur
create or replace function public.reminder_tick()
returns int
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
  n int := 0;
  wa_token text;
  wa_phone_id text;
begin
  select v into wa_token    from public.config where k = 'wa_token';
  select v into wa_phone_id from public.config where k = 'wa_phone_id';

  for r in
    select a.*
    from public.appointments a
    where a.reminder_sent_at is null
      and a.status in ('pending','confirmed')
      and a.sms = true
      and (a.date + a.time::time) at time zone 'Europe/Istanbul'
          between now() + interval '55 minutes'
              and now() + interval '65 minutes'
  loop
    -- test modu: token yok → sadece kaydet
    insert into public.notifications (appointment_id, status, to_phone, payload)
    values (
      r.id,
      case when wa_token is null or wa_phone_id is null then 'dry_run' else 'queued' end,
      r.phone,
      jsonb_build_object(
        'name', r.name, 'date', r.date, 'time', r.time,
        'service', r.service, 'staff', r.staff, 'price', r.price
      )
    );

    update public.appointments set reminder_sent_at = now() where id = r.id;
    n := n + 1;
  end loop;

  return n;
end;
$$;

grant execute on function public.reminder_tick() to authenticated;

-- 4) 5 dakikada bir otomatik çalıştır (pg_cron)
create extension if not exists pg_cron;

select cron.unschedule('wa-reminder') where exists (select 1 from cron.job where jobname = 'wa-reminder');
select cron.schedule('wa-reminder', '*/5 * * * *', $$select public.reminder_tick();$$);

-- 5) kontrol
select 'KURULUM TAMAM' as sonuc,
       (select count(*) from cron.job where jobname = 'wa-reminder') as cron_job,
       (select count(*) from information_schema.columns
        where table_name='appointments' and column_name='reminder_sent_at') as kolon;
