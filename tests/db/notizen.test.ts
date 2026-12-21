import { readdirSync, readFileSync } from "node:fs";
import { randomUUID } from "node:crypto";
import { Client } from "pg";
import { afterAll, beforeAll, describe, expect, it } from "vitest";

// Schema wie in der CI: das eine Schema, das die Migrationen anlegen (nicht fest im Test).
function schemaAusMigrationen(): string {
  const ordner = "supabase/migrations";
  for (const datei of readdirSync(ordner).sort()) {
    const m = readFileSync(`${ordner}/${datei}`, "utf8").match(
      /create schema(?: if not exists)? "?([a-z0-9_]+)/i,
    );
    if (m) return m[1];
  }
  throw new Error("Keine Migration legt ein Schema an");
}

const schema = schemaAusMigrationen();
const db = new Client({ connectionString: process.env.DATABASE_URL });
const a = randomUUID();
const b = randomUUID();

async function als<T>(nutzer: string, fn: () => Promise<T>): Promise<T> {
  await db.query("begin");
  try {
    await db.query("set local role authenticated");
    await db.query("select set_config('request.jwt.claims', $1, true)", [
      JSON.stringify({ sub: nutzer, role: "authenticated" }),
    ]);
    return await fn();
  } finally {
    await db.query("rollback");
  }
}

beforeAll(async () => {
  await db.connect();
  for (const id of [a, b]) {
    await db.query("insert into auth.users (id, email) values ($1, $2)", [
      id,
      `${id}@test.invalid`,
    ]);
  }
});

afterAll(async () => {
  await db.end();
});

describe("notizen mit RLS", () => {
  it("jeder sieht nur die eigenen Notizen", async () => {
    const sichtbar = await als(a, async () => {
      await db.query(`insert into "${schema}".notizen (text) values ($1)`, [
        "von a",
      ]);
      const eigene = await db.query(`select text from "${schema}".notizen`);
      await db.query("select set_config('request.jwt.claims', $1, true)", [
        JSON.stringify({ sub: b, role: "authenticated" }),
      ]);
      const fremde = await db.query(`select text from "${schema}".notizen`);
      return { eigene: eigene.rows.length, fremde: fremde.rows.length };
    });
    expect(sichtbar).toEqual({ eigene: 1, fremde: 0 });
  });

  it("niemand legt Notizen für andere an", async () => {
    await expect(
      als(a, () =>
        db.query(
          `insert into "${schema}".notizen (owner_id, text) values ($1, $2)`,
          [b, "fremd"],
        ),
      ),
    ).rejects.toThrow(/row-level security/);
  });
});
