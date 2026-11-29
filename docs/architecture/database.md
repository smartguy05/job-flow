# Database layer

Implemented in `src/db/index.ts`. Uses Drizzle ORM over two interchangeable drivers.

## Versions

| Component | Version | Notes |
|---|---|---|
| PostgreSQL server (Compose) | 19 (`postgres:19-alpine`) | Upgrading from 17: [deployment](../operations/deployment.md#upgrading-postgresql-17--19) |
| `drizzle-orm` / `drizzle-kit` | 0.45.x / 0.31.x | Latest stable line (1.0 is still a release candidate) |
| `postgres` (postgres.js) | 4.x | See notes below |
| `@electric-sql/pglite` | 0.6.x | Embeds PostgreSQL 19, so tests run the same major as production |

postgres.js 4 notes (verified by `src/db/driver.test.ts` against a real PG 19 server):

- **ESM-only** — the default import `import postgres from "postgres"` is unchanged.
- **Server-side parameter typing** (`infer: false` default). Drizzle serializes `Date`,
  boolean, bytea and array parameters per column, so no `infer: true` override is needed;
  Dates round-trip exactly, including when the process is not in UTC.
- **`PGSSLMODE` is now honored** — see [configuration](../operations/configuration.md).
- `bytea` comes back as a `Buffer` (pglite returns `Uint8Array`); the schema's custom
  `bytea` type normalizes both to `Buffer`.

## Driver selection

```
usePglite = USE_PGLITE === "1" || (NODE_ENV === "test" && USE_PGLITE !== "0")
```

- **Production/dev** → `postgres.js` (`drizzle-orm/postgres-js`), connecting to
  `DATABASE_URL` (pool `max: 10`).
- **Tests** → `@electric-sql/pglite` (`drizzle-orm/pglite`), an in-process Postgres. With
  Vitest `isolate: true`, each test file gets its own fresh in-memory DB. `USE_PGLITE=0`
  forces postgres.js under test, which the optional real-server run (`TEST_DATABASE_URL`)
  uses. See [testing](../operations/testing.md).

Both expose the identical `PgDatabase` query-builder API, so all call sites are
driver-agnostic. The exported `Db` type is the `postgres.js` type; the pglite instance is
bridged with a cast.

## Lazy `db` proxy

`db` is a `Proxy` that constructs the real client on first property access, not at import:

```ts
export const db: Db = new Proxy({} as Db, { get(_t, prop) { /* build on first use */ } });
```

This matters because `next build` imports every route module to collect metadata. Eager
construction would call `postgres(DATABASE_URL)` at import and throw when `DATABASE_URL`
is unset during build. The proxy defers the connection to the first real query at runtime.

## Migrations

- Generated into `drizzle/` by `npx drizzle-kit generate` (dialect `postgresql`, config in
  `drizzle.config.ts`).
- Applied by `runMigrations()` in `src/db/index.ts`, which picks the migrator matching the
  active driver (`postgres-js/migrator` or `pglite/migrator`).
- **At startup**, `src/instrumentation.ts` calls `runMigrations()` once when the Next
  server boots (Node runtime only), with a short retry loop so the app tolerates Postgres
  still coming up. Set `SKIP_DB_MIGRATE=1` to skip (e.g. build-time image assembly).
- **In tests**, `vitest.setup.ts` calls `runMigrations()` per file before seeding.

Recent additions: `0004_concerned_lord_hawal.sql` creates `interview_questions` and
`application_question_state` (FKs with cascade, unique `app_question_state_uniq`, and
`interview_questions_user_app_idx`). `0005_cynical_george_stacy.sql` creates the
employment-history tables `jobs`, `job_compensation`, `job_benefits` and `journal_entries`
(unique `jobs_user_application_uq`; see [employment history](../features/employment-history.md)).
`0006_gigantic_ricochet.sql` creates `inventions` (see [prior inventions](../features/prior-inventions.md)).

### Migration parity

The same generated SQL must apply cleanly on both pglite and real Postgres. After
generating, verify against a throwaway Postgres:

```bash
docker run -d --name pgtest -e POSTGRES_USER=jobflow -e POSTGRES_PASSWORD=jobflow \
  -e POSTGRES_DB=jobflow -p 55432:5432 postgres:19-alpine
DATABASE_URL=postgres://jobflow:jobflow@localhost:55432/jobflow npx drizzle-kit migrate
TEST_DATABASE_URL=postgres://jobflow:jobflow@localhost:55432/jobflow npm test   # whole suite on postgres.js
docker rm -f pgtest
```

## Query conventions

- The API is **async**: `await db.select()...`, `await db.insert()...`. There is no
  `.get()/.all()/.run()` (those were the sync SQLite API).
- Single row: `const [row] = await db.select()...limit(1)`.
- Insert returning: `const [row] = await db.insert()...returning({ id })`.
- Upsert: `.onConflictDoUpdate({ target, set })` — for composite PKs, `target` is an array
  of columns (e.g. `[settings.userId, settings.key]`).

## Related

- [Data model](data-model.md) · [Testing](../operations/testing.md) ·
  [Configuration](../operations/configuration.md) · [Deployment](../operations/deployment.md)
