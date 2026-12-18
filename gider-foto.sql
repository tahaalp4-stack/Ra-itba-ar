alter table public.expenses add column if not exists receipt text default '';

drop function if exists public.owner_add_expense(text, date, text, numeric, text, text);

create or replace function public.owner_add_expense(p_key text, p_date date, p_title text, p_amount numeric, p_category text, p_note text, p_receipt text)
returns uuid language plpgsql security definer set search_path = public as $fn$
declare v_id uuid;
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  insert into public.expenses (expense_date, title, amount, category, note, receipt)
  values (coalesce(p_date, current_date),
          coalesce(nullif(btrim(p_title),''),'Gider'),
          coalesce(p_amount,0),
          coalesce(nullif(p_category,''),'Diğer'),
          coalesce(p_note,''),
          coalesce(p_receipt,''))
  returning id into v_id;
  return v_id;
end;
$fn$;

grant execute on function public.owner_add_expense(text, date, text, numeric, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

select 'MAKBUZ ALANI KURULDU' as sonuc;
