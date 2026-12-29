// Testhelfer der Akzeptanztests: legen Nutzer im Wegwerf-Stack an und lesen die Daten im Schema der App.
// Das Schema kommt wie in der App aus APP_SCHEMA (CI: app-e2e reicht es per $GITHUB_ENV an die Testschritte).
import { createClient, type SupabaseClient } from "@supabase/supabase-js";

function pflicht(name: string): string {
  const wert = process.env[name];
  if (!wert) {
    throw new Error(`${name} fehlt in der Umgebung des Testschritts`);
  }
  return wert;
}

function schema(): string {
  return pflicht("APP_SCHEMA");
}

export async function neuerNutzer(): Promise<SupabaseClient> {
  const url = pflicht("SUPABASE_URL");
  const admin = createClient(url, pflicht("SUPABASE_SECRET_KEY"), {
    auth: { persistSession: false },
  });
  const email = `t-${crypto.randomUUID()}@test.invalid`;
  const password = crypto.randomUUID();
  const neu = await admin.auth.admin.createUser({
    email,
    password,
    email_confirm: true,
  });
  if (neu.error) throw neu.error;
  const nutzer = createClient(url, pflicht("SUPABASE_PUBLISHABLE_KEY"), {
    auth: { persistSession: false },
  });
  const login = await nutzer.auth.signInWithPassword({ email, password });
  if (login.error) throw login.error;
  return nutzer;
}

export async function notizAnlegen(
  nutzer: SupabaseClient,
  text: string,
): Promise<void> {
  const { error } = await nutzer
    .schema(schema())
    .from("notizen")
    .insert({ text });
  if (error) throw new Error(`notizen anlegen: ${error.message}`);
}

/** App-Variable aus tests/e2e/app.env: in der CI für App und Testschritte dieselbe Datei. */
export function appName(): string {
  return pflicht("APP_NAME");
}

export async function notizenLesen(nutzer: SupabaseClient): Promise<string[]> {
  const { data, error } = await nutzer
    .schema(schema())
    .from("notizen")
    .select("text");
  if (error) throw new Error(`notizen lesen: ${error.message}`);
  return (data ?? []).map((z: { text: string }) => z.text);
}
