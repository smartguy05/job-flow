// Runs before each test file (isolate: true → each file is its own process with fresh
// globals). Uses an embedded in-process Postgres (pglite) so every file gets an isolated
// DB, migrated + seeded with a test user here.

// Optional: TEST_DATABASE_URL=postgres://… runs the suite through postgres.js against a
// real server instead. Each test file gets its own throwaway database (created here,
// dropped after the file) so files stay isolated exactly as with pglite.
const testDbUrl = process.env.TEST_DATABASE_URL;
if (testDbUrl) {
  const { default: postgres } = await import("postgres");
  const name = `jobflow_test_${process.pid}_${Math.random().toString(36).slice(2, 8)}`;
  const admin = postgres(testDbUrl, { max: 1, onnotice: () => {} });
  await admin.unsafe(`CREATE DATABASE "${name}"`);
  await admin.end();
  const url = new URL(testDbUrl);
  url.pathname = `/${name}`;
  process.env.DATABASE_URL = url.toString();
  process.env.USE_PGLITE = "0";
  afterAll(async () => {
    const dropper = postgres(testDbUrl, { max: 1, onnotice: () => {} });
    await dropper.unsafe(`DROP DATABASE IF EXISTS "${name}" WITH (FORCE)`);
    await dropper.end();
  });
} else {
  process.env.USE_PGLITE = "1";
}
process.env.SESSION_SECRET ||= "test-session-secret-at-least-32-characters-long";
process.env.APP_BASE_URL ||= "http://localhost:3000";
process.env.OIDC_ISSUER ||= "https://authentik.test/application/o/jobflow";
process.env.OIDC_CLIENT_ID ||= "test-client";
process.env.OIDC_CLIENT_SECRET ||= "test-secret";

const { db, schema, runMigrations } = await import("@/db");
const { sealSession, SESSION_COOKIE } = await import("@/lib/auth/session");

await runMigrations();

const [user] = await db
  .insert(schema.users)
  .values({ sub: "test-user-sub", email: "tester@example.com", name: "Tester" })
  .returning();

globalThis.__testUserId = user.id;
globalThis.__testCookie = `${SESSION_COOKIE}=${await sealSession({
  userId: user.id,
  sub: user.sub,
  email: user.email ?? undefined,
  name: user.name ?? undefined,
})}`;
