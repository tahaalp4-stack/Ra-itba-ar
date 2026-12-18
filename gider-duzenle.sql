create or replace function public.owner_update_expense(
  p_key text, p_id uuid, p_date date, p_title text, p_amount numeric,
  p_category text, p_note text, p_receipt text
)
returns boolean language plpgsql security definer set search_path = public as $fn$
begin
  if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then
    raise exception 'yetkisiz' using errcode = '28000';
  end if;
  update public.expenses set
    expense_date = coalesce(p_date, expense_date),
    title        = coalesce(nullif(btrim(p_title),''), title),
    amount       = coalesce(p_amount, amount),
    category     = coalesce(nullif(p_category,''), category),
    note         = coalesce(p_note, note),
    receipt      = coalesce(p_receipt, receipt)
  where id = p_id;
  return found;
end;
$fn$;

grant execute on function public.owner_update_expense(text, uuid, date, text, numeric, text, text, text) to anon, authenticated;
notify pgrst, 'reload schema';

select 'GIDER DUZENLEME KURULDU' as sonuc;
