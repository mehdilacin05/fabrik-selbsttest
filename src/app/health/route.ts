import { connection, NextResponse } from "next/server";
import { datenbankPruefen } from "@/lib/db";
import { pflicht } from "@/lib/umgebung";

// 200 mit revision, wenn die Datenbank im Schema aus APP_SCHEMA antwortet; sonst 503.
export async function GET() {
  await connection();
  const revision = process.env.GIT_SHA ?? "unbekannt"; // standardwert: lokal ohne Build-Argument
  try {
    const app = pflicht("APP_NAME"); // kommt in app-e2e aus tests/e2e/app.env (keine Workflow-Änderung)
    await datenbankPruefen();
    return NextResponse.json({ status: "ok", revision, app });
  } catch (fehler) {
    const grund = fehler instanceof Error ? fehler.message : String(fehler);
    console.error(`health: ${grund}`);
    return NextResponse.json(
      { status: "fehler", revision, grund },
      { status: 503 },
    );
  }
}
