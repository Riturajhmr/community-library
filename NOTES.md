# Community Library Assignment

## Bugs Found in the Original Migration

- `loans` was created before `books`, although `loans.book_id` references `books.id`. PostgreSQL cannot create that foreign key until `books` exists.
- The loan column was named `ratng`, while its check constraint referred to `rating`, so the original table definition failed.
- RLS was enabled on `books` without a public `SELECT` policy, preventing anonymous catalogue reads through RLS.

The current `migration_broken.sql` working copy creates `books` before `loans`, uses `rating`, adds a public books read policy, and retains its verification block.

## Hardest Bug

The migration dependency and rating typo caused direct SQL definition failures. Reservation eligibility and return notifications add a concurrency challenge: checking availability and updating loans must coordinate so parallel operations do not make decisions from conflicting book state.

`migration_002.sql` locks the relevant book row before checking active loans. Loan inserts and return updates take the same book-row lock, serializing those operations for that book under the usual `READ COMMITTED` isolation level. Reservation updates do not take a book lock, avoiding a reservation-row/book-row lock cycle with the return trigger. Higher isolation levels can still produce serialization failures, and concurrent multi-book batch operations can still deadlock; callers should retry transactions aborted by PostgreSQL.

## Reservation Design

`reservations` stores its UUID, member and book foreign keys, status, reservation time, and nullable `notified_at`. Allowed statuses are `pending`, `notified`, `fulfilled`, and `cancelled`. New requests start as pending. Open requests can move from pending to notified, fulfilled, or cancelled; notified requests can move to fulfilled or cancelled. Member/book identity is immutable, and closed reservations cannot be reopened.

A partial unique index on `(member_id, book_id)` for `pending` and `notified` rows prevents duplicate open reservations for the same member and book. `migration_002.sql` defines a database trigger that permits a new reservation only when `copies_total` is valid and the count of loans with `returned_on IS NULL` is at least that total.

When a loan changes from unreturned to returned, the trigger in `migration_002.sql` selects the oldest pending reservation for that book, ordered by `reserved_at` and then ID, and updates it to `notified` with `notified_at`. This updates the database only; no email or push notification is implemented.

`migration_002.sql` enables RLS on reservations, defines no policies, and revokes table privileges from `PUBLIC`, `anon`, and `authenticated`. The existing schema does not map `members.id` to Supabase Auth user IDs, so an ownership policy cannot safely compare `member_id` with `auth.uid()`. Member-scoped reservation access remains unavailable until an explicit Auth-to-member mapping and policies are designed.

## Popular Books Edge Function

The GET endpoint is deployed at:

<https://rtwxxchifxtvmyccgcfd.supabase.co/functions/v1/popular-books>

It queries loan rows joined to book titles and authors, counts loans by book (including returned and currently active loans), sorts by borrow count descending with title as a tie-breaker, and returns the top three as JSON. It returns HTTP 405 for methods other than GET (apart from CORS preflight), and generic HTTP 500 responses for database or server errors while logging details server-side. The service-role key is read from the Edge Function environment; it is not embedded in the frontend.

## Frontend

`index.html` is a standalone HTML file with inline CSS and JavaScript. It loads the catalogue directly from the Supabase REST API and loads the three popular books from the Edge Function. It requires no build process or local application server and can be opened directly in a browser. The browser uses the Supabase anon public key for these public reads.

## Verification

The following successful results were reported for the project; they were not rerun during this notes update:

- Database: `members`, `books`, and `loans` exist; 8 books and 8 loans exist.
- Anonymous Supabase Data API access returned book titles and authors.
- The Popular Books Edge Function returned HTTP 200.
- The frontend loaded 3 popular books and 8 catalogue books.
- Phase 2 reservation table, RLS configuration, indexes, triggers, and function security were verified through read-only database queries.
- A temporary loan and a pending reservation were inserted successfully.
- A duplicate open reservation for the same member and book was rejected by the partial unique index with PostgreSQL error `23505`.
- Available-copy rejection and the return-notification trigger were not fully functionally tested.

`migration_002.sql` contains structural and security verification notices, but its embedded verification block was not run. No PASS/FAIL result from running that block is recorded here.
