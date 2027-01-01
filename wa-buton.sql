-- ============================================================
--  WHATSAPP HATIRLATMA BUTONLARI (Onayla / İptal Et / Değiştir)
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Idempotent: birden fazla kez çalıştırılabilir.
-- ============================================================

-- ------------------------------------------------------------
-- 1) Buton aksiyonu: müşteri WhatsApp'taki butona bastığında
--    webhook bu fonksiyonu çağırır.
--    - Onayla  → randevu "confirmed" olur, işletme sahibine bildirim gider
--    - İptal Et → randevu "cancelled" olur, sahibine bildirim gider
--    - Değiştir → randevu olduğu gibi kalır, sahibine "değiştirmek istiyor"
--                 bildirimi gider, müşteriye randevu linki yollanır
-- ------------------------------------------------------------
create or replace function public.wa_button_action(
  p_phone text,
  p_action text,
  p_business_id uuid default null,
  p_name text default ''
)
returns text language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  a public.appointments;
  v_act text;
  v_phone text;
  v_when timestamptz;
  v_tarih text;
  v_text text;
  v_reply text;
  v_body jsonb;
  v_link text;
begin
  -- buton yazısı / payload'ı → eylem (Türkçe karakterler dahil)
  v_act := lower(translate(coalesce(p_action, ''), 'İIŞĞÜÖÇ', 'iisguco'));
  if v_act like '%onay%' or v_act like '%confirm%' or v_act like '%accept%' then
    v_act := 'onayla';
  elsif v_act like '%iptal%' or v_act like '%cancel%' or v_act like '%reddet%' then
    v_act := 'iptal';
  elsif v_act like '%değiş%' or v_act like '%degis%' or v_act like '%resched%' or v_act like '%change%' then
    v_act := 'degistir';
  else
    return 'bilinmeyen';
  end if;

  if p_business_id is not null then
    select * into b from public.businesses where id = p_business_id;
  end if;
  if b.id is null then
    b := public._biz(null);
  end if;
  if b.id is null then return 'isletme yok'; end if;

  v_phone := regexp_replace(coalesce(p_phone, ''), '\D', '', 'g');
  if length(v_phone) < 10 then return 'telefon gecersiz'; end if;

  -- bu numaraya ait en yakın aktif randevu
  select x.* into a from public.appointments x
   where x.business_id = b.id
     and right(regexp_replace(coalesce(x.phone, ''), '\D', '', 'g'), 10) = right(v_phone, 10)
     and x.status in ('pending', 'confirmed')
     and ((x.date::text || ' ' || x.time)::timestamp at time zone 'Europe/Istanbul') >= now() - interval '3 hours'
   order by x.date, x.time
   limit 1;

  if a.id is null then
    insert into public.wa_messages (business_id, phone, name, text, direction)
    values (b.id, v_phone, coalesce(p_name, ''), '⚠️ WhatsApp butonuna basıldı (' || coalesce(p_action, '') || ') ama bu numaraya ait aktif randevu bulunamadı.', 'in');
    return 'randevu yok';
  end if;

  v_when := ((a.date::text || ' ' || a.time)::timestamp at time zone 'Europe/Istanbul');
  v_tarih := to_char(a.date, 'DD.MM.YYYY');
  v_link := 'https://randevumpro.com.tr/?isletme=' || coalesce(b.slug, 'rasit-basar');

  if v_act = 'onayla' then
    update public.appointments
       set status = 'confirmed', last_msg = 'onay', last_msg_at = now()
     where id = a.id;
    v_text := '✅ MÜŞTERİ ONAYLADI: ' || coalesce(a.name, '') || ' · ' || v_tarih || ' ' || a.time
              || coalesce(' · ' || nullif(a.service, ''), '');
    v_reply := 'Randevunuz onaylandı. ' || v_tarih || ' ' || a.time
               || ' — ' || coalesce(nullif(b.name, ''), 'RandevumPro') || '. Görüşmek üzere!';

  elsif v_act = 'iptal' then
    update public.appointments
       set status = 'cancelled', last_msg = 'iptal', last_msg_at = now()
     where id = a.id;
    v_text := '❌ MÜŞTERİ İPTAL ETTİ: ' || coalesce(a.name, '') || ' · ' || v_tarih || ' ' || a.time
              || coalesce(' · ' || nullif(a.service, ''), '');
    v_reply := 'Randevunuz iptal edildi. ' || v_tarih || ' ' || a.time
               || ' — ' || coalesce(nullif(b.name, ''), 'RandevumPro')
               || '. Yeni randevu için: ' || v_link;

  else -- degistir
    update public.appointments
       set last_msg = 'degistirme-istegi', last_msg_at = now()
     where id = a.id;
    v_text := '🔄 MÜŞTERİ DEĞİŞTİRMEK İSTİYOR: ' || coalesce(a.name, '') || ' · ' || v_tarih || ' ' || a.time
              || coalesce(' · ' || nullif(a.service, ''), '') || ' · Tel: ' || coalesce(a.phone, '');
    v_reply := 'Randevunuzu değiştirmek için yeni bir randevu oluşturabilirsiniz: ' || v_link
               || ' — ' || coalesce(nullif(b.name, ''), 'RandevumPro');
  end if;

  -- panel sohbetine düşer + ntfy push gider (trigger aşağıda)
  insert into public.wa_messages (business_id, phone, name, text, direction)
  values (b.id, v_phone, coalesce(nullif(p_name, ''), a.name, ''), v_text, 'in');

  -- müşteriye kısa cevap (buton cevabı 24 saatlik pencereyi açar)
  if coalesce(b.wa_token, '') <> '' and coalesce(b.wa_phone_number_id, '') <> '' then
    if left(v_phone, 1) = '0' then v_phone := '9' || v_phone; end if;
    if length(v_phone) = 10 then v_phone := '90' || v_phone; end if;
    v_body := jsonb_build_object(
      'messaging_product', 'whatsapp',
      'to', v_phone,
      'type', 'text',
      'text', jsonb_build_object('body', v_reply)
    );
    perform net.http_post(
      url := 'https://graph.facebook.com/v21.0/' || b.wa_phone_number_id || '/messages',
      body := v_body,
      headers := jsonb_build_object('Authorization', 'Bearer ' || b.wa_token, 'Content-Type', 'application/json')
    );
  end if;

  return 'ok:' || v_act;
end;
$$;

grant execute on function public.wa_button_action(text, text, uuid, text) to anon, authenticated;

-- ------------------------------------------------------------
-- 2) Bildirim başlığı: iptal/onay isteklerinde push başlığı net olsun
-- ------------------------------------------------------------
create or replace function public.on_wa_message()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  b public.businesses;
  v_topic text;
  v_url text;
  v_msg text;
  v_who text;
  v_title text;
  v_prio int;
begin
  if coalesce(NEW.direction, 'in') <> 'in' then return NEW; end if;
  select * into b from public.businesses where id = NEW.business_id;
  v_topic := coalesce(nullif(b.ntfy_topic, ''), (select v from public.config where k = 'ntfy_topic'));
  v_url := coalesce(nullif(b.panel_url, ''), (select v from public.config where k = 'panel_url'));
  if coalesce(v_topic, '') = '' then return NEW; end if;
  v_who := coalesce(nullif(NEW.name, ''), NEW.phone);
  v_title := 'Yeni WhatsApp mesajı';
  v_prio := 4;
  if NEW.text like '❌%' then
    v_title := 'Randevu iptal edildi'; v_prio := 5;
    v_msg := NEW.text || chr(10) || 'Telefon: ' || NEW.phone;
  elsif NEW.text like '✅%' then
    v_title := 'Randevu onaylandı'; v_prio := 4;
    v_msg := NEW.text || chr(10) || 'Telefon: ' || NEW.phone;
  elsif NEW.text like '🔄%' then
    v_title := 'Randevu değişikliği istendi'; v_prio := 5;
    v_msg := NEW.text || chr(10) || 'Telefon: ' || NEW.phone;
  else
    v_msg := 'Kimden: ' || v_who || chr(10) || 'Telefon: ' || NEW.phone || chr(10) || left(coalesce(NEW.text, ''), 200);
  end if;
  perform net.http_post(
    url := 'https://ntfy.sh',
    body := jsonb_build_object(
      'topic', v_topic,
      'message', v_msg,
      'title', v_title,
      'priority', v_prio,
      'click', coalesce(v_url, 'https://randevumpro.com.tr/panel.html')
    ),
    headers := jsonb_build_object('Content-Type', 'application/json')
  );
  return NEW;
end;
$$;

drop trigger if exists trg_wa_message on public.wa_messages;
create trigger trg_wa_message after insert on public.wa_messages
for each row execute function public.on_wa_message();

notify pgrst, 'reload schema';

select 'WHATSAPP BUTONLARI KURULDU' as sonuc;
