import { createClient } from "@supabase/supabase-js";
import { appSchema, pflicht } from "./umgebung";

/** Fragt die Datenbank über die Daten-API im Schema aus APP_SCHEMA. Wirft bei jedem Fehler. */
export async function datenbankPruefen(): Promise<void> {
  const schema = appSchema();
  const db = createClient(
    pflicht("SUPABASE_URL"),
    pflicht("SUPABASE_PUBLISHABLE_KEY"),
    { auth: { persistSession: false } },
  );
  const { data, error } = await db.schema(schema).rpc("gesund");
  if (error) {
    throw new Error(`Datenbank (${schema}): ${error.message}`);
  }
  if (data !== true) {
    throw new Error(`Datenbank (${schema}): gesund() lieferte ${String(data)}`);
  }
}
