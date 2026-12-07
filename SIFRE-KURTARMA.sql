-- ============================================================
--  PANEL ŞİFRESİNİ (owner_key) SIFIRLAMA
--  Supabase → SQL Editor → New query → yapıştır → Run
--  Alttaki yeni şifreyi kendine göre değiştir.
-- ============================================================

insert into public.config (k, v)
values ('owner_key', 'YENI-SIFRENIZ')
on conflict (k) do update set v = excluded.v;

select 'ŞİFRE GÜNCELLENDİ' as sonuc, v as yeni_sifre from public.config where k = 'owner_key';
