-- ============================================================================
-- COMMUNITY LIBRARY — RESERVATIONS
-- Part 2 of the assignment.
--
-- Requires the members, books, and loans tables from migration_broken.sql.
-- This migration records reservation state. It does not send notifications.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. RESERVATIONS
-- ----------------------------------------------------------------------------

create table public.reservations (
  id          uuid primary key default gen_random_uuid(),
  member_id   uuid not null references public.members(id) on delete cascade,
  book_id     uuid not null references public.books(id) on delete cascade,
  status      text not null default 'pending',
  reserved_at timestamptz not null default now(),
  notified_at timestamptz,
  constraint reservations_status_valid
    check (status in ('pending', 'notified', 'fulfilled', 'cancelled'))
);


-- ----------------------------------------------------------------------------
-- 2. INDEXES
-- ----------------------------------------------------------------------------

-- A member may have only one open reservation for a given book.
create unique index idx_reservations_member_book_open
  on public.reservations (member_id, book_id)
  where status in ('pending', 'notified');

-- Supports finding open reservations for a book, including its queue.
create index idx_reservations_book_status
  on public.reservations (book_id, status);


-- ----------------------------------------------------------------------------
-- 3. RESERVATION ELIGIBILITY AND LOAN LOCKING
--
-- Serialize reservation checks with loan inserts and return updates by locking
-- the related book row. Under the normal READ COMMITTED isolation level, the
-- eligibility check then sees the committed loan state after acquiring lock.
-- ----------------------------------------------------------------------------

create function public.lock_loan_book_rows()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
begin
  if tg_op = 'INSERT' then
    perform b.id
      from public.books as b
     where b.id = new.book_id
     for update;
  else
    -- Lock both books in a stable order if a loan's book_id is changed.
    perform b.id
      from public.books as b
     where b.id in (old.book_id, new.book_id)
     order by b.id
     for update;
  end if;

  return new;
end;
$$;

create trigger loans_lock_book_rows
  before insert or update of book_id, returned_on on public.loans
  for each row
  execute function public.lock_loan_book_rows();


create function public.validate_reservation_eligibility()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_copies_total integer;
  v_active_loans bigint;
begin
  if tg_op = 'UPDATE' then
    -- Reservation identity cannot be changed after insertion. A new request
    -- can be created instead of moving an existing request to another member
    -- or book.
    if new.member_id is distinct from old.member_id then
      raise exception 'A reservation member_id cannot be changed';
    end if;
    if new.book_id is distinct from old.book_id then
      raise exception 'A reservation book_id cannot be changed';
    end if;

    -- Permit forward lifecycle changes, and allow other fields to be updated
    -- without reacquiring the book lock. Closed reservations cannot be reopened.
    if new.status is not distinct from old.status then
      return new;
    end if;

    if old.status = 'pending'
       and new.status in ('notified', 'fulfilled', 'cancelled') then
      return new;
    end if;

    if old.status = 'notified'
       and new.status in ('fulfilled', 'cancelled') then
      return new;
    end if;

    raise exception 'Invalid reservation status transition: % -> %', old.status, new.status;
  elsif new.status is distinct from 'pending' then
    -- Every newly created reservation starts in the pending state.
    raise exception 'New reservations must start with pending status';
  end if;

  -- New reservations require every copy to be on loan. Locking the book row
  -- serializes this check with loan inserts and returns for this same book.
  select b.copies_total
    into v_copies_total
    from public.books as b
   where b.id = new.book_id
   for update;

  if not found then
    raise exception 'Cannot reserve unknown book %', new.book_id;
  end if;

  if v_copies_total is null or v_copies_total <= 0 then
    raise exception 'Cannot reserve book % with no configured copies', new.book_id;
  end if;

  select pg_catalog.count(*)
    into v_active_loans
    from public.loans as l
   where l.book_id = new.book_id
     and l.returned_on is null;

  if v_active_loans < v_copies_total then
    raise exception 'Book % still has an available copy', new.book_id;
  end if;

  return new;
end;
$$;

create trigger reservations_check_eligibility
  before insert or update of member_id, book_id, status on public.reservations
  for each row
  execute function public.validate_reservation_eligibility();


-- ----------------------------------------------------------------------------
-- 4. RETURN NOTIFICATION STATE
--
-- On a loan's first return, mark the oldest pending reservation for that book
-- as notified. This records state only; it does not send email or push notices.
-- ----------------------------------------------------------------------------

create function public.notify_next_reservation_on_return()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, pg_temp
as $$
declare
  v_reservation_id uuid;
begin
  select r.id
    into v_reservation_id
    from public.reservations as r
   where r.book_id = new.book_id
     and r.status = 'pending'
   order by r.reserved_at, r.id
   limit 1
   for update;

  if v_reservation_id is not null then
    update public.reservations
       set status = 'notified',
           notified_at = pg_catalog.now()
     where id = v_reservation_id
       and status = 'pending';
  end if;

  return new;
end;
$$;

-- Supabase migrations normally run as postgres. These privileged owners let
-- the SECURITY DEFINER triggers perform their scoped work despite RLS; keep
-- direct function execution revoked from client roles below.
alter function public.lock_loan_book_rows() owner to postgres;
alter function public.validate_reservation_eligibility() owner to postgres;
alter function public.notify_next_reservation_on_return() owner to postgres;

create trigger loans_notify_next_reservation
  after update of returned_on on public.loans
  for each row
  when (old.returned_on is null and new.returned_on is not null
        and old.book_id = new.book_id)
  execute function public.notify_next_reservation_on_return();


-- ----------------------------------------------------------------------------
-- 5. ROW LEVEL SECURITY AND PRIVILEGES
--
-- Auth user IDs are not currently mapped to members.id. Keep reservations
-- inaccessible to client roles until a verified ownership mapping exists.
-- No ownership policies are created here.
-- ----------------------------------------------------------------------------

alter table public.reservations enable row level security;

revoke all on table public.reservations from public, anon, authenticated;
revoke all on function public.lock_loan_book_rows() from public, anon, authenticated;
revoke all on function public.validate_reservation_eligibility() from public, anon, authenticated;
revoke all on function public.notify_next_reservation_on_return() from public, anon, authenticated;


-- ----------------------------------------------------------------------------
-- 6. VERIFICATION
-- ----------------------------------------------------------------------------

do $$
declare v_ok boolean;
begin
  select count(*) = 1 into v_ok
    from information_schema.tables
   where table_schema = 'public'
     and table_name = 'reservations'
     and table_type = 'BASE TABLE';
  raise notice '[1/12] reservations table exists .... %', case when v_ok then 'PASS' else 'FAIL' end;

  select count(*) = 6 into v_ok
    from information_schema.columns
   where table_schema = 'public'
     and table_name = 'reservations'
     and (column_name, data_type) in (
       ('id', 'uuid'),
       ('member_id', 'uuid'),
       ('book_id', 'uuid'),
       ('status', 'text'),
       ('reserved_at', 'timestamp with time zone'),
       ('notified_at', 'timestamp with time zone')
     );
  raise notice '[2/12] required columns exist ....... %', case when v_ok then 'PASS' else 'FAIL' end;

  select count(*) = 2 into v_ok
    from pg_catalog.pg_constraint as fk
    join pg_catalog.pg_class as src on src.oid = fk.conrelid
    join pg_catalog.pg_namespace as src_ns on src_ns.oid = src.relnamespace
    join pg_catalog.pg_class as dst on dst.oid = fk.confrelid
    join pg_catalog.pg_namespace as dst_ns on dst_ns.oid = dst.relnamespace
    join pg_catalog.pg_attribute as src_col
      on src_col.attrelid = fk.conrelid
     and src_col.attnum = fk.conkey[1]
    join pg_catalog.pg_attribute as dst_col
      on dst_col.attrelid = fk.confrelid
     and dst_col.attnum = fk.confkey[1]
   where fk.contype = 'f'
     and pg_catalog.array_length(fk.conkey, 1) = 1
     and pg_catalog.array_length(fk.confkey, 1) = 1
     and src_ns.nspname = 'public'
     and src.relname = 'reservations'
     and ((src_col.attname = 'member_id'
           and dst_ns.nspname = 'public'
           and dst.relname = 'members'
           and dst_col.attname = 'id')
       or (src_col.attname = 'book_id'
           and dst_ns.nspname = 'public'
           and dst.relname = 'books'
           and dst_col.attname = 'id'));
  raise notice '[3/12] member and book foreign keys .... %', case when v_ok then 'PASS' else 'FAIL' end;

  select exists (
    select 1
    from pg_catalog.pg_index as i
      join pg_catalog.pg_class as idx on idx.oid = i.indexrelid
      join pg_catalog.pg_class as tbl on tbl.oid = i.indrelid
      join pg_catalog.pg_namespace as ns on ns.oid = tbl.relnamespace
     where ns.nspname = 'public'
       and tbl.relname = 'reservations'
       and idx.relname = 'idx_reservations_member_book_open'
       and i.indisunique
       and i.indpred is not null
       and pg_catalog.pg_get_indexdef(i.indexrelid) like '%(member_id, book_id)%'
       and pg_catalog.strpos(pg_catalog.pg_get_expr(i.indpred, i.indrelid), 'pending') > 0
       and pg_catalog.strpos(pg_catalog.pg_get_expr(i.indpred, i.indrelid), 'notified') > 0
  ) into v_ok;
  raise notice '[4/12] open reservation unique index .... %', case when v_ok then 'PASS' else 'FAIL' end;

  select exists (
    select 1
    from pg_catalog.pg_constraint as c
      join pg_catalog.pg_class as tbl on tbl.oid = c.conrelid
      join pg_catalog.pg_namespace as ns on ns.oid = tbl.relnamespace
     where ns.nspname = 'public'
       and tbl.relname = 'reservations'
       and c.conname = 'reservations_status_valid'
       and c.contype = 'c'
       and pg_catalog.strpos(pg_catalog.pg_get_constraintdef(c.oid), 'pending') > 0
       and pg_catalog.strpos(pg_catalog.pg_get_constraintdef(c.oid), 'notified') > 0
       and pg_catalog.strpos(pg_catalog.pg_get_constraintdef(c.oid), 'fulfilled') > 0
       and pg_catalog.strpos(pg_catalog.pg_get_constraintdef(c.oid), 'cancelled') > 0
  ) into v_ok;
  raise notice '[5/12] valid status constraint ......... %', case when v_ok then 'PASS' else 'FAIL' end;

  select relrowsecurity into v_ok
    from pg_catalog.pg_class as c
    join pg_catalog.pg_namespace as n on n.oid = c.relnamespace
   where n.nspname = 'public'
     and c.relname = 'reservations';
  raise notice '[6/12] row level security enabled ...... %', case when v_ok then 'PASS' else 'FAIL' end;

  select exists (
    select 1
      from pg_catalog.pg_index as i
      join pg_catalog.pg_class as idx on idx.oid = i.indexrelid
      join pg_catalog.pg_class as tbl on tbl.oid = i.indrelid
      join pg_catalog.pg_namespace as ns on ns.oid = tbl.relnamespace
     where ns.nspname = 'public'
       and tbl.relname = 'reservations'
       and idx.relname = 'idx_reservations_book_status'
       and not i.indisunique
       and i.indpred is null
       and pg_catalog.pg_get_indexdef(i.indexrelid) like '%(book_id, status)%'
  ) into v_ok;
  raise notice '[7/12] book/status lookup index ........ %', case when v_ok then 'PASS' else 'FAIL' end;

  select pg_catalog.count(*) = 0 into v_ok
    from pg_catalog.pg_policies
   where schemaname = 'public'
     and tablename = 'reservations';
  raise notice '[8/12] reservations has zero policies .... %', case when v_ok then 'PASS' else 'FAIL' end;

  select not (
    pg_catalog.has_table_privilege('anon', 'public.reservations', 'SELECT')
    or pg_catalog.has_table_privilege('anon', 'public.reservations', 'INSERT')
    or pg_catalog.has_table_privilege('anon', 'public.reservations', 'UPDATE')
    or pg_catalog.has_table_privilege('anon', 'public.reservations', 'DELETE')
    or pg_catalog.has_table_privilege('anon', 'public.reservations', 'TRUNCATE')
    or pg_catalog.has_table_privilege('anon', 'public.reservations', 'REFERENCES')
    or pg_catalog.has_table_privilege('anon', 'public.reservations', 'TRIGGER')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'SELECT')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'INSERT')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'UPDATE')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'DELETE')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'TRUNCATE')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'REFERENCES')
    or pg_catalog.has_table_privilege('authenticated', 'public.reservations', 'TRIGGER')
  ) into v_ok;
  raise notice '[9/12] client table privileges restricted %', case when v_ok then 'PASS' else 'FAIL' end;

  select count(*) = 3 into v_ok
    from pg_catalog.pg_trigger as t
    join pg_catalog.pg_class as tbl on tbl.oid = t.tgrelid
    join pg_catalog.pg_namespace as ns on ns.oid = tbl.relnamespace
   where ns.nspname = 'public'
     and not t.tgisinternal
     and ((tbl.relname = 'loans'
           and t.tgname in ('loans_lock_book_rows', 'loans_notify_next_reservation'))
       or (tbl.relname = 'reservations'
           and t.tgname = 'reservations_check_eligibility'));
  raise notice '[10/12] eligibility and return triggers .. %', case when v_ok then 'PASS' else 'FAIL' end;

  select pg_catalog.count(*) = 3 into v_ok
    from pg_catalog.pg_proc as p
    join pg_catalog.pg_namespace as n on n.oid = p.pronamespace
   where n.nspname = 'public'
     and p.proname in (
       'lock_loan_book_rows',
       'validate_reservation_eligibility',
       'notify_next_reservation_on_return'
     )
     and p.prosecdef
     and pg_catalog.pg_get_userbyid(p.proowner) = 'postgres'
     and p.proconfig is not null
     and pg_catalog.strpos(p.proconfig::text, 'search_path=pg_catalog, pg_temp') > 0;
  raise notice '[11/12] trigger functions are secured ..... %', case when v_ok then 'PASS' else 'FAIL' end;

  select not (
    pg_catalog.has_function_privilege('anon', 'public.lock_loan_book_rows()', 'EXECUTE')
    or pg_catalog.has_function_privilege('authenticated', 'public.lock_loan_book_rows()', 'EXECUTE')
    or pg_catalog.has_function_privilege('anon', 'public.validate_reservation_eligibility()', 'EXECUTE')
    or pg_catalog.has_function_privilege('authenticated', 'public.validate_reservation_eligibility()', 'EXECUTE')
    or pg_catalog.has_function_privilege('anon', 'public.notify_next_reservation_on_return()', 'EXECUTE')
    or pg_catalog.has_function_privilege('authenticated', 'public.notify_next_reservation_on_return()', 'EXECUTE')
  ) into v_ok;
  raise notice '[12/12] trigger functions not client-callable %', case when v_ok then 'PASS' else 'FAIL' end;
end$$;

-- END MIGRATION
