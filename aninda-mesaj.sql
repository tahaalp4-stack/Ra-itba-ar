-- ============================================================
--  RANDEVU OLUŞUR OLUŞMAZ ANINDA WHATSAPP MESAJI (veritabanı tetikleyicisi)
--  Supabase → SQL Editor → New query → yapıştır → Run
-- ============================================================
create or replace function public.on_appointment_created()
returns trigger
language plpgsql
security definer
set search_path = public
as $fn$
declare
  s        public.wa_settings;
  v_phone  text;
  v_tarih  text;
  v_gun    text;
  v_hizmet text;
  v_not    text;
  v_params jsonb;
  v_tpl    text;
begin
  -- ayarlar açık mı?
  select * into s from public.wa_settings where id = 1;
  if s is null or not s.enabled or not coalesce(s.booking_enabled, true) then
    return new;
  end if;
  if not coalesce(new.sms, false) then
    return new;
  end if;

  v_phone := regexp_replace(coalesce(new.phone,''), '\D', '', 'g');
  if left(v_phone,1) = '0' then v_phone := '9' || v_phone; end if;
  if length(v_phone) < 11 then
    return new;
  end if;

  v_gun := case extract(dow from new.date)
             when 0 then 'Pazar' when 1 then 'Pazartesi' when 2 then 'Salı'
             when 3 then 'Çarşamba' when 4 then 'Perşembe' when 5 then 'Cuma'
             else 'Cumartesi' end;
  v_tarih  := to_char(new.date, 'DD.MM.YYYY') || ' ' || v_gun;
  v_hizmet := coalesce(new.service,'') || case when coalesce(new.price,'') <> '' then ' (' || new.price || ')' else '' end;
  v_not    := coalesce(nullif(btrim(coalesce(new.note,'')), ''), '-');
  v_tpl    := coalesce(nullif(s.booking_template_name,''), s.template_name);

  v_params := jsonb_build_array(
    jsonb_build_object('type','text','text', coalesce(new.name,'')),
    jsonb_build_object('type','text','text', v_tarih),
    jsonb_build_object('type','text','text', coalesce(new.time,'')),
    jsonb_build_object('type','text','text', v_hizmet),
    jsonb_build_object('type','text','text', v_not)
  );

  perform public.wa_send_template(new.phone, v_tpl, v_params);

  update public.appointments
     set created_msg_sent_at = now()
   where id = new.id;

  return new;
end;
$fn$;

drop trigger if exists trg_appointment_created on public.appointments;
create trigger trg_appointment_created
  after insert on public.appointments
  for each row execute function public.on_appointment_created();

notify pgrst, 'reload schema';

select 'ANINDA MESAJ TETIKLEYICISI KURULDU' as sonuc;
