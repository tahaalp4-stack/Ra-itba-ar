-- ============================================================
--  GELEN WHATSAPP MESAJI → NTFY BİLDİRİMİ + OKUNMAMIŞ SAYACI
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
create extension if not exists pg_net;

alter table public.wa_messages add column if not exists read_at timestamptz;

insert into public.config (k, v) values ('ntfy_topic', 'rasitbasar-642518e4')
  on conflict (k) do update set v = excluded.v;
insert into public.config (k, v) values ('panel_url', 'https://rasitbasarhairdesigner.netlify.app/panel.html')
  on conflict (k) do nothing;

-- gelen mesaj yazılınca telefonuna push at
create or replace function public.on_wa_message()
returns trigger language plpgsql security definer set search_path = public as $fn$
declare
  v_topic text;
  v_url text;
  v_msg text;
  v_who text;
begin
  if coalesce(NEW.direction, 'in') <> 'in' then return NEW; end if;
  select v into v_topic from public.config where k = 'ntfy_topic';
  select v into v_url from public.config where k = 'panel_url';
  if coalesce(v_topic, '') = '' then return NEW; end if;
  v_who := coalesce(nullif(NEW.name, ''), NEW.phone);
  v_msg := 'Kimden: ' || v_who || chr(10) || 'Telefon: ' || NEW.phone || chr(10) || left(coalesce(NEW.text, ''), 200);
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object('topic', v_topic, 'message', v_msg, 'title', 'Yeni WhatsApp mesajı', 'priority', 4, 'click', coalesce(v_url, 'https://rasitbasarhairdesigner.netlify.app/panel.html')),
    headers := jsonb_build_object('Content-Type', 'application/json')
  );
  return NEW;
end;
$fn$;

drop trigger if exists trg_wa_message on public.wa_messages;
create trigger trg_wa_message after insert on public.wa_messages
for each row execute function public.on_wa_message();

-- panel sohbeti açınca o numaranın gelen mesajlarını okundu işaretle
create or replace function public.owner_messages_read(p_key text, p_phone text)
returns void language plpgsql security definer set search_path = public as $fn$
declare v_last text;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  v_last := right(regexp_replace(coalesce(p_phone, ''), '\D', '', 'g'), 10);
  update public.wa_messages
     set read_at = now()
   where direction = 'in' and read_at is null
     and right(regexp_replace(phone, '\D', '', 'g'), 10) = v_last;
end;
$fn$;
grant execute on function public.owner_messages_read(text, text) to anon, authenticated;

notify pgrst, 'reload schema';
select 'MESAJ BİLDİRİMİ KURULDU' as sonuc;
