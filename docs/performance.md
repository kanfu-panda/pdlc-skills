# Performance and databases

**English** · **[中文](./performance.zh-CN.md)** · [← Back to the README](../README.md)

N+1 queries and missing indexes slip through because "no N+1" used to be something the model ticked after reading the code. Now every step leaves something you can check, and nothing is tied to one database or ORM (MySQL, MariaDB and PostgreSQL all work):

- **Written down:** the PRD states performance as numbers; the design lists each query's filter and sort columns, expected rows, the index it uses and the query count
- **Measured:** `/pdlc-tdd` writes **query-count assertions** for list and batch paths (run with N rows and 2N rows; the count must not change), so an N+1 turns the unit tests red and the state can't advance; an optional `perf` command (a load test or benchmark that exits non-zero over budget) runs at review and in `/pdlc-quality`
- **Found:** `/pdlc-adopt scan --slow-log <log>` ranks a MySQL slow log or PostgreSQL duration log into a Top N by total time, or uses the database's own statement statistics when there is no slow log (`--top-sql`); EXPLAIN exported as JSON and handed to review or `/pdlc-perf` names large full scans, whole-index scans and big sorts, and for joins also a join column without an index, type or charset mismatches (including MySQL's `SHOW WARNINGS` 1739), fan-out inflating a `SUM`, functions on a column, leading-wildcard `LIKE` and deep `OFFSET`
- **From the app's own SQL log:** `pdlc-sqllog.sh` reads the statement log your ORM already prints (MyBatis `==> Preparing`, Hibernate, p6spy, Django, SQLAlchemy, GORM, sqlx), flags the same statement run over and over with different parameters in one thread (an N+1, or row-by-row writes in a loop), and turns a logged statement back into SQL you can EXPLAIN
- **Indexes nobody needs:** `/pdlc-adopt scan --indexes <file>` names duplicate indexes, ones covered by a longer index, and ones unused for 30+ days (MySQL / MariaDB / PostgreSQL), with hide-first-then-drop statements
- **Locks too:** `/pdlc-adopt scan --locks <file>` reads InnoDB STATUS, the error log or a PostgreSQL log and lists both sides of a deadlock with their statements and locks, long transactions and lock waits
- **Safe calls and contracts:** `/pdlc-review` compares changed endpoints, RPC methods and messages with the released version and flags breaking changes; it also checks timeouts, retries, idempotency and transaction boundaries in the changed code, plus dialogs closed mid-submit, uploads read before the login check, and decoded image / archive size
- **Safe changes:** `/pdlc-db-migrate` checks every migration against a safety list (non-blocking index builds, `ALGORITHM=INSTANT`, `CONCURRENTLY`, lock timeouts, dropping a column across two releases); an optional `migration_lint` (squawk, `atlas migrate lint`) runs at review

All read-only, no database connection. Any query counter works: Hibernate Statistics, datasource-proxy, Django `assertNumQueries`, SQLAlchemy events, sqlx tracing or the statement log. Design: [ADR 0010](./decisions/0010-performance-evidence-contract.md).
