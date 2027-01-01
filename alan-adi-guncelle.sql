-- Alan adı randevumpro.com.tr oldu → panel/bildirim linklerini güncelle
update public.config set v = replace(v, 'randevumpro.netlify.app', 'randevumpro.com.tr')
 where v like '%randevumpro.netlify.app%';
update public.businesses set panel_url = replace(panel_url, 'randevumpro.netlify.app', 'randevumpro.com.tr')
 where panel_url like '%randevumpro.netlify.app%';
update public.businesses set reminder_template = replace(reminder_template, 'randevumpro.netlify.app', 'randevumpro.com.tr')
 where reminder_template like '%randevumpro.netlify.app%';
update public.businesses set booking_template = replace(booking_template, 'randevumpro.netlify.app', 'randevumpro.com.tr')
 where booking_template like '%randevumpro.netlify.app%';
notify pgrst, 'reload schema';
select 'ALAN ADI LINKLERI GUNCELLENDI' as sonuc;
