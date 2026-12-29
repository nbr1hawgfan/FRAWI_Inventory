/* Load paperwork (Franklin 3.4): outbound scans from S:\billing\~~Warehouse Scan Folders\~~~ 5th Street Paperwork.
   Files sit in the private bucket cust-bols under FRAWI/paper/. The app reads through the customer-paperwork edge function;
   Sync-Paperwork.ps1 on APP02 writes with the service key. Loads are matched when the list is read, so a scan made the day
   before a truck leaves finds its load by itself. Nothing here touches CFMOTO's signed BOLs (cust_bol_*). */
create table if not exists public.cust_paper_settings (
  customer text primary key, enabled boolean not null default false,   -- false = only LWH and admin logins see paperwork
  start_date date not null, max_total_gb numeric not null default 70, last_run timestamptz, last_result jsonb);
create table if not exists public.cust_paper (
  id uuid primary key default gen_random_uuid(), customer text not null, file_key text not null, file_name text not null,
  path text not null unique, bytes bigint, pages int, scanned_at timestamptz not null,
  kind text not null, ship_date date, trailer text, pro bigint, revised boolean not null default false, partial boolean not null default false,
  load_pro bigint, hidden boolean not null default false, set_by text, set_at timestamptz, added_at timestamptz not null default now(),
  unique (customer, file_key));
alter table public.cust_paper_settings enable row level security;
alter table public.cust_paper enable row level security;
revoke all on public.cust_paper_settings, public.cust_paper from anon, authenticated;

/* What a file name says. kind: outbound (use it), review (LWH decides), inbound / billing / other (never copied). */
create or replace function public.cust_paper_parse(p_name text) returns jsonb language plpgsql immutable set search_path to 'public' as $$
declare k text := regexp_replace(regexp_replace(upper(trim(p_name)), '\.PDF$', ''), '\s+', ' ', 'g'); m text[]; d date; tr text; p bigint; kind text; begin
  m := regexp_match(k, '(?<![\d-])(\d{1,2})-(\d{1,2})-(\d{4}|\d{2})(?![\d-])');
  if m is not null then begin d := make_date(case when length(m[3]) = 2 then 2000 + m[3]::int else m[3]::int end, m[1]::int, m[2]::int); exception when others then d := null; end; end if;
  m := regexp_match(k, '(?<!\d)(1\d{6})(?!\d)'); if m is not null then p := m[1]::bigint; end if;
  m := regexp_match(k, '(?:TRAILER|TRLR|TRL|\yTR)\.?\s*#*\s*(\d{3,})'); tr := m[1];
  if tr is null and d is not null then m := regexp_match(k, '(?<![\d-])([2-9]\d{5})(?![\d-])'); tr := m[1]; end if;
  kind := case
    when k !~ 'FRAN[A-Z]' or k ~ 'TRANE' then 'other'
    when k ~ '(\yACC\d*\y|CHARGE|INVOICE|INTERNAL|CANCEL|OVERTIME|CORRECT TAG)' then 'billing'
    when k ~ '(INBOUND|\yIN[- ]OUT\y|\yIN$)' then 'inbound'
    when k ~ 'AFTER HOUR' then 'review'
    when tr is not null or (p is not null and k ~ '(OUTBOUND|LOAD|FS ?1)') then 'outbound'
    when k ~ '(CANBY|ENGINE|TANKS|RETURN|RACKING)' then 'inbound'
    else 'review' end;
  return jsonb_build_object('kind', kind, 'ship_date', d, 'trailer', tr, 'pro', p, 'revised', k ~ '(REVISED|CORRECTED|AMENDED)', 'partial', k ~ 'TOP SHEET');
end $$;

/* APP02 job, step 1: here are the files; which ones do you want? */
create or replace function public.cust_paper_plan(p_customer text, p_files jsonb) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare c text := upper(trim(p_customer)); s cust_paper_settings; gb numeric := cust_bol_storage_gb(); res jsonb; up jsonb; begin
  select * into s from cust_paper_settings where customer = c;
  if not found then raise exception 'Paperwork is not set up for %.', c; end if;
  with f as (select cust_bol_key(x->>'name') k, x->>'name' as name, x->>'folder' folder, (x->>'modified')::timestamptz at, (x->>'size')::bigint size, cust_paper_parse(x->>'name') i
               from jsonb_array_elements(p_files) x),
  ok as (select * from f where k is not null and coalesce((i->>'ship_date')::date, at::date) >= s.start_date),
  want as (select distinct on (k) * from ok where i->>'kind' in ('outbound', 'review')
              and not exists (select 1 from cust_paper p where p.customer = c and (p.file_key = ok.k or (p.bytes = ok.size and p.scanned_at = ok.at))) order by k, at),
  uniq as (select distinct on (size, at) * from want order by size, at, k)          -- same scan saved under two names
  select coalesce(jsonb_agg(jsonb_build_object('name', name, 'folder', folder, 'path', c || '/paper/' || regexp_replace(k, '[^A-Z0-9_-]', '_', 'g') || '_' || left(md5(k), 6) || '.pdf') order by at), '[]'::jsonb),
         (select jsonb_object_agg(kind, n) from (select i->>'kind' kind, count(distinct k) n from ok group by 1) z)
    into up, res from uniq;
  res := jsonb_build_object('paused', gb >= s.max_total_gb, 'storage_gb', gb, 'waiting', jsonb_array_length(up), 'kinds', coalesce(res, '{}'::jsonb));
  /* some loads keep the trailer only in load_details, which is not kept long: settle those now */
  update cust_paper p set load_pro = x.pro, set_by = 'Load details', set_at = now()
    from (select max(pro_number::bigint) pro, load_date, trailer from load_details where upper(trim(customer)) = c and direction = 'Outbound' and pro_number ~ '^\d+$' and trailer ~ '^\d{3,}$'
           group by load_date, trailer having count(distinct pro_number) = 1) x
   where p.customer = c and p.load_pro is null and p.pro is null and p.kind = 'outbound' and p.ship_date = x.load_date and p.trailer = x.trailer;
  update cust_paper_settings set last_run = now(), last_result = res where customer = c;
  return res || jsonb_build_object('upload', case when gb >= s.max_total_gb then '[]'::jsonb else up end);
end $$;

/* step 2: the file is in storage, record it */
create or replace function public.cust_paper_done(p_customer text, p_name text, p_path text, p_modified timestamptz, p_pages int) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare c text := upper(trim(p_customer)); sz bigint; i jsonb := cust_paper_parse(p_name); begin
  if p_path not like c || '/paper/%' then raise exception 'That file belongs to another customer.'; end if;
  select (metadata->>'size')::bigint into sz from storage.objects where bucket_id = 'cust-bols' and name = p_path;
  if not found then raise exception 'The file did not finish uploading.'; end if;
  insert into cust_paper (customer, file_key, file_name, path, bytes, pages, scanned_at, kind, ship_date, trailer, pro, revised, partial)
    values (c, cust_bol_key(p_name), p_name, p_path, sz, nullif(p_pages, 0), p_modified, i->>'kind', (i->>'ship_date')::date, i->>'trailer', (i->>'pro')::bigint, (i->>'revised')::boolean, (i->>'partial')::boolean)
    on conflict (customer, file_key) do nothing;
  return '{"ok":true}'::jsonb;
end $$;

create or replace function public.cust_paper_loads(p_customer text) returns table (pro bigint, ref text, d date, trailer text)
language sql stable security definer set search_path to 'public' as $$
  select inv_receipt, min(bill_to_ref), max(event_date), substring(max(carrier) from '-\s*(\d{3,})') from cust_unit_events
   where customer = p_customer and event_type = 'Outbound' and inv_receipt is not null
     and coalesce(consignee, '') !~* 'GHOST' and coalesce(bill_to_ref, '') !~* 'CORRECT' group by inv_receipt $$;

/* Every scan with the load it belongs to. Order: set by LWH, load number, ship date + trailer, then trailer with only one possible load.
   show: ok = customer sees it, review = LWH only, old = a full revised scan replaced it (a smaller one is only a new top page, so both stay), wait = no load yet and the truck has not left. */
create or replace function public.cust_paper_rows(p_customer text) returns table (id uuid, load_pro bigint, ref text, ship_date date, trailer text, pages int, bytes bigint,
  revised boolean, scanned_at timestamptz, file_name text, path text, show text)
language sql stable security definer set search_path to 'public' as $$
  with l as materialized (select * from cust_paper_loads(p_customer)),
  p as materialized (select * from cust_paper where customer = p_customer and not hidden),
  s1 as materialized (select p.*, coalesce(p.load_pro, (select l.pro from l where l.pro = p.pro), (select min(l.pro) from l where l.ref = 'FS' || p.pro),
           case when p.kind = 'outbound' then (select min(l.pro) from l where l.d = p.ship_date and l.trailer = p.trailer having count(*) = 1) end) hit from p),
  s2 as (select s1.*, coalesce(s1.hit, case when s1.kind = 'outbound' and s1.trailer is not null then (select min(l.pro) from l
            where l.trailer = s1.trailer and l.pro not in (select x.hit from s1 x where x.hit is not null)
              and case when s1.ship_date is not null then abs(l.d - s1.ship_date) <= 2 else l.d - (s1.scanned_at at time zone 'America/Chicago')::date between 0 and 6 end
            having count(*) = 1) end) lp from s1),
  s3 as (select s2.*, l.ref lref, coalesce(l.d, s2.ship_date) dd, coalesce(s2.trailer, l.trailer) tt from s2 left join l on l.pro = s2.lp)
  select a.id, a.lp, a.lref, a.dd, a.tt, a.pages, a.bytes, a.revised, a.scanned_at, a.file_name, a.path,
    case when exists (select 1 from s3 b where b.revised and not b.partial and (b.kind = 'outbound' or b.set_by is not null) and b.bytes >= a.bytes * 0.9 and b.scanned_at > a.scanned_at and b.id <> a.id
                        and (b.lp = a.lp or (a.lp is null and b.lp is null and b.ship_date = a.ship_date and b.trailer = a.trailer))) then 'old'
         when a.kind = 'review' and a.set_by is null then 'review'
         when a.lp is not null then 'ok'
         when a.kind = 'outbound' and a.pro is not null and a.scanned_at > now() - interval '3 days' then 'wait'
         when a.ship_date is null or a.trailer is null then 'review'
         when a.ship_date >= (now() at time zone 'America/Chicago')::date then 'wait' else 'ok' end
    from s3 a $$;

create or replace function public.cust_paper_list(p_customer text, p_staff boolean) returns jsonb
language sql stable security definer set search_path to 'public' as $$
  with r as materialized (select * from cust_paper_rows(upper(trim(p_customer)))), s as (select * from cust_paper_settings where customer = upper(trim(p_customer)))
  select jsonb_build_object('on', coalesce(s.enabled, false) or p_staff, 'enabled', coalesce(s.enabled, false), 'start', s.start_date,
    'papers', case when s.enabled or p_staff then coalesce((select jsonb_agg(jsonb_build_array(id, load_pro, ref, ship_date, trailer, pages, bytes, revised, scanned_at) order by ship_date desc, scanned_at desc) from r where show = 'ok'), '[]'::jsonb) else '[]'::jsonb end,
    'staff', case when p_staff then jsonb_build_object('last_run', s.last_run, 'result', s.last_result,
      'review', coalesce((select jsonb_agg(jsonb_build_array(id, file_name, scanned_at, pages) order by scanned_at desc) from r where show = 'review'), '[]'::jsonb),
      'waiting', (select count(*) from r where show = 'wait'),
      'missing', coalesce((select jsonb_agg(jsonb_build_array(l.pro, l.ref, l.d, l.trailer) order by l.d desc) from cust_paper_loads(s.customer) l
                    where l.d >= s.start_date and l.d < (now() at time zone 'America/Chicago')::date and l.pro not in (select load_pro from r where load_pro is not null)), '[]'::jsonb)) end)
  from (select 1) o left join s on true $$;

/* LWH puts a scan on a load, or hides it. */
create or replace function public.cust_paper_set(p_customer text, p_id uuid, p_ref text, p_hide boolean, p_user text) returns jsonb
language plpgsql security definer set search_path to 'public' as $$
declare c text := upper(trim(p_customer)); l record; n text; begin
  if p_hide then update cust_paper set hidden = true, set_by = p_user, set_at = now() where customer = c and id = p_id returning file_name into n;
    if n is null then raise exception 'That scan was not found.'; end if; return jsonb_build_object('ok', true, 'name', n); end if;
  select * into l from cust_paper_loads(c) x where upper(x.ref) = upper(trim(p_ref)) or x.pro::text = regexp_replace(p_ref, '\D', '', 'g') limit 1;
  if l.pro is null then raise exception 'No load has the number %.', p_ref; end if;
  update cust_paper set load_pro = l.pro, set_by = p_user, set_at = now() where customer = c and id = p_id returning file_name into n;
  if n is null then raise exception 'That scan was not found.'; end if;
  return jsonb_build_object('ok', true, 'name', n, 'ref', l.ref);
end $$;

do $$ declare f record; begin
  for f in select oid::regprocedure p from pg_proc where pronamespace = 'public'::regnamespace and proname like 'cust\_paper\_%' loop
    execute format('revoke all on function %s from public, anon, authenticated', f.p);
    execute format('grant execute on function %s to service_role', f.p);
  end loop; end $$;
insert into public.cust_paper_settings (customer, start_date) values ('FRAWI', '2026-01-01') on conflict do nothing;
