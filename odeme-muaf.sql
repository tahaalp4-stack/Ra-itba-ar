-- ============================================================
--  ÖDEME TAKİBİNDEN MUAF İŞLETME: SADECE RAŞİT BAŞAR
--  Supabase → SQL Editor → New query → yapıştır → Run
--
--  Amaç:
--   • SADECE "rasit-basar" işletmesi otomatik pasifleştirmeden
--     muaf tutulur (auto_suspend = false) — her zaman aktif kalır.
--   • Diğer TÜM mevcut işletmelerde otomatik pasifleştirme AÇIK
--     olur (auto_suspend = true).
--   • Bundan sonra eklenecek yeni işletmelerde de otomatik
--     pasifleştirme varsayılan olarak AÇIK gelir (auto_suspend
--     kolonunun varsayımı true'dur — bkz. otomatik-pasif.sql).
--     Dilersen admin panelinden işletme bazında kapatabilirsin.
--
--  Birden fazla kez çalıştırılabilir (idempotent).
-- ============================================================

-- 0) Kolon varsayımının açık (true) olduğundan emin ol
--    (otomatik-pasif.sql ile aynı; burada da garanti altına alınır)
alter table public.businesses
  alter column auto_suspend set default true;

-- 1) Raşit Başar dışındaki TÜM işletmelerde otomatik pasifleştirmeyi AÇ
update public.businesses
   set auto_suspend = true
 where slug <> 'rasit-basar';

-- 2) Sadece Raşit Başar'ı muaf tut (her zaman aktif kalsın)
update public.businesses
   set auto_suspend = false
 where slug = 'rasit-basar';

-- 3) Kontrol
notify pgrst, 'reload schema';
select 'ÖDEME MUAFİYETİ GÜNCELLENDİ (sadece Raşit Başar muaf)' as sonuc;
select slug, active, auto_suspend, auto_suspended, payment_status, next_payment_date
  from public.businesses order by created_at;
