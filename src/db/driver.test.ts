// Driver contract tests: the value types and query shapes the app relies on, exercised
// through the real `db` so they cover whichever driver is active — pglite by default, or
// postgres.js against a real server when TEST_DATABASE_URL is set (see vitest.setup.ts).
// Guards the postgres.js v4 upgrade (server-side parameter typing, binary bytea, ESM-only).
import { and, eq, gte, inArray, isNull, lt } from "drizzle-orm";
import { db, schema } from "@/db";
import { insertApp } from "@/test/req";

const userId = () => globalThis.__testUserId;

describe("database driver contract", () => {
  it("round-trips timestamptz Date values exactly, including in comparisons", async () => {
    const appliedAt = new Date("2026-03-15T23:30:45.123Z");
    const id = await insertApp({ appliedAt, nextActionDate: new Date("2026-03-16T00:15:00.000Z") });

    const [row] = await db
      .select()
      .from(schema.applications)
      .where(eq(schema.applications.id, id));
    expect(row.appliedAt).toBeInstanceOf(Date);
    expect(row.appliedAt?.toISOString()).toBe("2026-03-15T23:30:45.123Z");
    expect(row.nextActionDate?.toISOString()).toBe("2026-03-16T00:15:00.000Z");

    // Date parameters in comparisons must be typed as timestamptz, not text.
    const hits = await db
      .select({ id: schema.applications.id })
      .from(schema.applications)
      .where(
        and(
          eq(schema.applications.id, id),
          gte(schema.applications.appliedAt, new Date("2026-03-15T23:30:45.000Z")),
          lt(schema.applications.appliedAt, new Date("2026-03-15T23:30:46.000Z")),
        ),
      );
    expect(hits).toEqual([{ id }]);
  });

  it("keeps Date values correct when the process is not in UTC", async () => {
    const prevTz = process.env.TZ;
    process.env.TZ = "America/New_York";
    try {
      const at = new Date("2026-07-04T02:00:00.000Z"); // still July 3rd in New York
      const id = await insertApp({ appliedAt: at });
      const [row] = await db
        .select({ appliedAt: schema.applications.appliedAt })
        .from(schema.applications)
        .where(eq(schema.applications.id, id));
      expect(row.appliedAt?.getTime()).toBe(at.getTime());
    } finally {
      if (prevTz === undefined) delete process.env.TZ;
      else process.env.TZ = prevTz;
    }
  });

  it("round-trips date (string mode) columns", async () => {
    const [job] = await db
      .insert(schema.jobs)
      .values({
        userId: userId(),
        company: "Initech",
        companyNormalized: "initech",
        title: "Engineer",
        startDate: "2020-01-31",
      })
      .returning();
    expect(job.startDate).toBe("2020-01-31");
    expect(job.endDate).toBeNull();
  });

  it("round-trips bytea as a Buffer with identical bytes", async () => {
    const appId = await insertApp();
    const bytes = Buffer.from([0x25, 0x50, 0x44, 0x46, 0x00, 0xff, 0x10, 0x80]);
    const [inserted] = await db
      .insert(schema.applicationFiles)
      .values({ userId: userId(), applicationId: appId, kind: "benefits", name: "a.pdf", mimeType: "application/pdf", size: bytes.length, data: bytes })
      .returning({ id: schema.applicationFiles.id });

    const [row] = await db
      .select({ data: schema.applicationFiles.data })
      .from(schema.applicationFiles)
      .where(eq(schema.applicationFiles.id, inserted.id));
    expect(Buffer.isBuffer(row.data)).toBe(true);
    expect(row.data.equals(bytes)).toBe(true);
  });

  it("binds boolean, integer and null parameters", async () => {
    const [inv] = await db
      .insert(schema.inventions)
      .values({ userId: userId(), title: "Widget", includeInResume: true, sortOrder: 7 })
      .returning();
    expect(inv.includeInResume).toBe(true);
    expect(inv.sortOrder).toBe(7);

    const found = await db
      .select({ id: schema.inventions.id })
      .from(schema.inventions)
      .where(
        and(
          eq(schema.inventions.includeInResume, true),
          eq(schema.inventions.sortOrder, 7),
          isNull(schema.inventions.notes),
        ),
      );
    expect(found).toEqual([{ id: inv.id }]);
  });

  it("binds array parameters for inArray on integer and uuid columns", async () => {
    const a = await insertApp({ company: "A Co" });
    const b = await insertApp({ company: "B Co" });
    await insertApp({ company: "C Co" });

    const rows = await db
      .select({ id: schema.applications.id })
      .from(schema.applications)
      .where(
        and(
          inArray(schema.applications.id, [a, b]),
          inArray(schema.applications.userId, [userId()]),
        ),
      );
    expect(rows.map((r) => r.id).sort((x, y) => x - y)).toEqual([a, b]);
  });

  it("commits transactions and rolls them back on error", async () => {
    const committed = await db.transaction(async (tx) => {
      const [c] = await tx
        .insert(schema.contacts)
        .values({ userId: userId(), name: "Committed" })
        .returning({ id: schema.contacts.id });
      return c.id;
    });

    await expect(
      db.transaction(async (tx) => {
        await tx.insert(schema.contacts).values({ userId: userId(), name: "Rolled back" });
        throw new Error("boom");
      }),
    ).rejects.toThrow("boom");

    const names = (
      await db
        .select({ name: schema.contacts.name })
        .from(schema.contacts)
        .where(eq(schema.contacts.userId, userId()))
    ).map((r) => r.name);
    expect(names).toContain("Committed");
    expect(names).not.toContain("Rolled back");
    expect(committed).toBeGreaterThan(0);
  });
});
