alter table public.wa_settings add column if not exists confirm_template_name text default 'randevu_onaylandi';

create or replace function public.send_wa_confirmed(p_key text, p_name text, p_phone text, p_tarih text, p_time text)
returns text language plpgsql security definer set search_path = public as $fn$
declare
  s public.wa_settings;
  v_params jsonb;
  v_tpl text;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  select * into s from public.wa_settings where id = 1;
  if s is null or coalesce(s.token,'') = '' then return 'kapali: WhatsApp ayarlari eksik'; end if;
  v_tpl := coalesce(nullif(s.confirm_template_name,''), 'randevu_onaylandi');
  v_params := jsonb_build_array(
    jsonb_build_object('type','text','text', coalesce(p_name,'')),
    jsonb_build_object('type','text','text', coalesce(p_tarih,'')),
    jsonb_build_object('type','text','text', coalesce(p_time,''))
  );
  return public.wa_send_template(p_phone, v_tpl, v_params);
end;
$fn$;

grant execute on function public.send_wa_confirmed(text, text, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

select 'ONAY MESAJI KURULDU' as sonuc;
