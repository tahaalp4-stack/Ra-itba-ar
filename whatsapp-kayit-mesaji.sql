-- ============================================================
--  SİTEDEN GELEN RANDEVUDA MÜŞTERİYE OTOMATİK WHATSAPP
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
create or replace function public.send_wa_booking_public(
  p_name text, p_phone text, p_date date, p_tarih text,
  p_time text, p_service text, p_note text
)
returns text language plpgsql security definer set search_path = public as $fn$
declare
  s public.wa_settings;
  v_phone text;
  v_tpl text;
  v_body jsonb;
  v_izin boolean;
begin
  select * into s from public.wa_settings where id = 1;
  if s is null or not s.enabled or coalesce(s.token,'') = '' or coalesce(s.phone_number_id,'') = '' then
    return 'kapali: WhatsApp ayarlari eksik';
  end if;
  if not coalesce(s.booking_enabled, true) then
    return 'kapali: kayit mesaji kapali';
  end if;

  /* yalnızca gerçek randevu kaydı varsa ve müşteri izin verdiyse gönder */
  select a.sms into v_izin
  from public.appointments a
  where a.phone = p_phone and a.date = p_date and a.time = p_time
  order by a.created_at desc nulls last
  limit 1;
  if v_izin is null then
    return 'hata: randevu kaydi bulunamadi';
  end if;
  if not v_izin then
    return 'kapali: musteri izin vermedi';
  end if;
  if exists (select 1 from public.appointments a
             where a.phone = p_phone and a.date = p_date and a.time = p_time
               and a.created_msg_sent_at is not null) then
    return 'zaten gonderildi';
  end if;

  v_phone := regexp_replace(coalesce(p_phone,''), '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  if length(v_phone) < 11 then return 'hata: telefon gecersiz'; end if;

  v_tpl := coalesce(nullif(s.booking_template_name,''), s.template_name);
  v_body := jsonb_build_object(
    'messaging_product','whatsapp','to',v_phone,'type','template',
    'template', jsonb_build_object(
      'name', v_tpl,
      'language', jsonb_build_object('code', s.template_lang),
      'components', jsonb_build_array(jsonb_build_object('type','body','parameters', jsonb_build_array(
        jsonb_build_object('type','text','text', coalesce(p_name,'')),
        jsonb_build_object('type','text','text', coalesce(p_tarih,'')),
        jsonb_build_object('type','text','text', coalesce(p_time,'')),
        jsonb_build_object('type','text','text', coalesce(p_service,'')),
        jsonb_build_object('type','text','text', coalesce(nullif(btrim(p_note),''), '-'))
      )))));
  perform net.http_post(
    url := 'https://graph.facebook.com/v21.0/' || s.phone_number_id || '/messages',
    body := v_body,
    headers := jsonb_build_object('Authorization','Bearer ' || s.token,'Content-Type','application/json')
  );
  update public.appointments set created_msg_sent_at = now()
   where phone = p_phone and date = p_date and time = p_time;
  return 'gonderildi: ' || v_phone || ' (sablon: ' || v_tpl || ')';
end;
$fn$;

grant execute on function public.send_wa_booking_public(text, text, date, text, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

select 'SITE KAYIT MESAJI KURULDU' as sonuc;
