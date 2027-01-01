-- Netlify adresi güncellemesi
-- Eski: https://rasitbasarhairdesigner.netlify.app
-- Yeni: https://randevumpro.netlify.app
--
-- Bu dosyayı Supabase > SQL Editor'de BİR KEZ çalıştırın.
-- (Yeni kurulumlarda gerekmez; yeni SQL dosyaları zaten güncel adresi kullanır.)

-- 1) Genel panel adresi (bildirimlerde tıklanacak link)
update public.config
   set v = 'https://randevumpro.netlify.app/panel.html'
 where k = 'panel_url'
   and v like '%rasitbasarhairdesigner.netlify.app%';

-- 2) İşletme bazlı panel adresi
update public.businesses
   set panel_url = replace(panel_url, 'rasitbasarhairdesigner.netlify.app', 'randevumpro.netlify.app')
 where panel_url like '%rasitbasarhairdesigner.netlify.app%';

-- 3) SMS / WhatsApp şablonlarında eski adres geçiyorsa
update public.businesses
   set reminder_template = replace(reminder_template, 'rasitbasarhairdesigner.netlify.app', 'randevumpro.netlify.app')
 where reminder_template like '%rasitbasarhairdesigner.netlify.app%';

update public.businesses
   set booking_template = replace(booking_template, 'rasitbasarhairdesigner.netlify.app', 'randevumpro.netlify.app')
 where booking_template like '%rasitbasarhairdesigner.netlify.app%';

-- Kontrol
select k, v from public.config where k = 'panel_url';
select slug, panel_url from public.businesses;
