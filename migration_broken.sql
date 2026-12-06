-- ============================================================================
-- COMMUNITY LIBRARY — DATABASE MIGRATION
-- Part 1 of the assignment.
--
-- Run this in your own Supabase project's SQL Editor.
-- It will not run successfully as written.
--
-- Do not rewrite the file from scratch. Find what is wrong and fix it.
-- Do not delete the verification block at the end.
-- ============================================================================


-- ----------------------------------------------------------------------------
-- 1. EXTENSIONS
-- ----------------------------------------------------------------------------

create extension if not exists "pgcrypto";


-- ----------------------------------------------------------------------------
-- 2. MEMBERS
-- ----------------------------------------------------------------------------

create table members (
  id          uuid primary key default gen_random_uuid(),
  full_name   text not null,
  email       text not null unique,
  joined_on   date not null default current_date,
  is_active   boolean not null default true
);


-- ----------------------------------------------------------------------------
-- ----------------------------------------------------------------------------
-- 3. BOOKS
-- ----------------------------------------------------------------------------

create table books (
  id            uuid primary key default gen_random_uuid(),
  title         text not null,
  author        text not null,
  isbn          text unique,
  published_year int,
  copies_total  int not null default 1
);


-- ----------------------------------------------------------------------------
-- 4. LOANS
--    Records which member borrowed which book, and whether it came back.
-- ----------------------------------------------------------------------------

create table loans (
  id           uuid primary key default gen_random_uuid(),
  member_id    uuid not null references members(id) on delete cascade,
  book_id      uuid not null references books(id) on delete cascade,
  borrowed_on  date not null default current_date,
  returned_on  date,
  rating       int,
  check (rating between 1 and 5)
);


-- ----------------------------------------------------------------------------
-- 5. INDEXES
-- ----------------------------------------------------------------------------

create index idx_loans_member on loans (member_id);
create index idx_loans_book   on loans (book_id);
create index idx_books_author on books (author);


-- ----------------------------------------------------------------------------
-- 6. ROW LEVEL SECURITY
--
--    The library catalogue is public — any visitor to the website should be
--    able to browse every book.
--
--    Member records and loan history are private and must never be readable
--    by the public.
-- ----------------------------------------------------------------------------

alter table members enable row level security;
alter table loans   enable row level security;
alter table books   enable row level security;

-- Books: the public catalogue is readable by everyone.
create policy books_public_read on books
  for select
  using (true);

-- Members: readable only by the member themselves.
create policy members_own_row on members
  for select
  using (auth.uid() = id);

-- Loans: readable only by the member who borrowed.
create policy loans_own_rows on loans
  for select
  using (auth.uid() = member_id);


-- ----------------------------------------------------------------------------
-- 7. SEED DATA
-- ----------------------------------------------------------------------------

insert into books (title, author, isbn, published_year, copies_total) values
  ('The Guide',                 'R K Narayan',       '9780143039648', 1958, 4),
  ('Midnight''s Children',      'Salman Rushdie',    '9780099578512', 1981, 3),
  ('Train to Pakistan',         'Khushwant Singh',   '9780143065883', 1956, 5),
  ('The White Tiger',           'Aravind Adiga',     '9781416562603', 2008, 2),
  ('A Suitable Boy',            'Vikram Seth',       '9780140247725', 1993, 2),
  ('Interpreter of Maladies',   'Jhumpa Lahiri',     '9780618101368', 1999, 3),
  ('The God of Small Things',   'Arundhati Roy',     '9780679457312', 1997, 4),
  ('Em and the Big Hoom',       'Jerry Pinto',       '9780670086283', 2012, 1);

insert into members (full_name, email) values
  ('Asha Menon',    'asha@example.com'),
  ('Ravi Deshpande','ravi@example.com'),
  ('Fatima Sheikh', 'fatima@example.com');


-- Loans: seeded so that borrow counts differ between books.
insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 30, current_date - 20
  from members m, books b
 where m.email = 'asha@example.com' and b.title = 'The Guide';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 25, current_date - 10
  from members m, books b
 where m.email = 'ravi@example.com' and b.title = 'The Guide';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 15, null
  from members m, books b
 where m.email = 'fatima@example.com' and b.title = 'The Guide';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 40, current_date - 35
  from members m, books b
 where m.email = 'asha@example.com' and b.title = 'Train to Pakistan';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 12, null
  from members m, books b
 where m.email = 'ravi@example.com' and b.title = 'Train to Pakistan';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 8, null
  from members m, books b
 where m.email = 'fatima@example.com' and b.title = 'The White Tiger';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 60, current_date - 50
  from members m, books b
 where m.email = 'asha@example.com' and b.title = 'The White Tiger';

insert into loans (member_id, book_id, borrowed_on, returned_on)
select m.id, b.id, current_date - 5, null
  from members m, books b
 where m.email = 'ravi@example.com' and b.title = 'A Suitable Boy';


-- ----------------------------------------------------------------------------
-- 8. VERIFICATION
--    All three lines must read PASS before you move on to Part 2.
-- ----------------------------------------------------------------------------

do $$
declare v_ok boolean;
begin
  select count(*) = 3 into v_ok
    from information_schema.tables
   where table_schema = 'public'
     and table_name in ('members','books','loans');
  raise notice '[1/3] three tables created ....... %', case when v_ok then 'PASS' else 'FAIL' end;

  select count(*) = 8 into v_ok from books;
  raise notice '[2/3] eight books seeded ......... %', case when v_ok then 'PASS' else 'FAIL' end;

  select count(*) = 8 into v_ok from loans;
  raise notice '[3/3] eight loans seeded ......... %', case when v_ok then 'PASS' else 'FAIL' end;
end$$;

-- END MIGRATION
