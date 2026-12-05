create table if not exists public.appointments (id uuid primary key default gen_random_uuid(), created_at timestamptz not null default now(), name text not null, phone text not null, date date not null, time text not null, minutes int not null default 30, service text not null default '', price text not null default '', staff text not null default '', note text not null default '', status text not null default 'pending', sms boolean not null default true, source text not null default 'web');

create index if not exists appointments_date_idx on public.appointments (date);

alter table public.appointments enable row level security;

drop policy if exists "anon_insert_appointments" on public.appointments;

create policy "anon_insert_appointments" on public.appointments for insert to anon with check (true);

create table if not exists public.config (k text primary key, v text not null);

alter table public.config enable row level security;

create or replace function public.busy_for(p_date date) returns table (slot_time text, minutes int, staff text) language sql security definer set search_path = public as $$ select a.time, greatest(5, least(600, a.minutes)), a.staff from public.appointments a where a.date = p_date and a.status <> 'cancelled'; $$;

create or replace function public.owner_list(p_key text) returns setof public.appointments language plpgsql security definer set search_path = public as $$ begin if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then raise exception 'yetkisiz' using errcode = '28000'; end if; return query select a.* from public.appointments a order by a.date, a.time; end; $$;

create or replace function public.owner_set_status(p_key text, p_id uuid, p_status text) returns boolean language plpgsql security definer set search_path = public as $$ begin if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then raise exception 'yetkisiz'; end if; update public.appointments set status = p_status where id = p_id; return found; end; $$;

grant execute on function public.busy_for(date) to anon, authenticated;

grant execute on function public.owner_list(text) to anon, authenticated;

grant execute on function public.owner_set_status(text, uuid, text) to anon, authenticated;

insert into public.config (k, v) values ('owner_key', 'SIFRENIZ') on conflict (k) do update set v = excluded.v;

select 'KURULUM TAMAM' as sonuc;

-- kalici silme (sahip sifresi ile)
create or replace function public.owner_delete(p_key text, p_id uuid) returns boolean language plpgsql security definer set search_path = public as $$ begin if p_key is null or p_key <> (select v from public.config where k = 'owner_key') then raise exception 'yetkisiz' using errcode = '28000'; end if; delete from public.appointments where id = p_id; return found; end; $$;

grant execute on function public.owner_delete(text, uuid) to anon, authenticated;
