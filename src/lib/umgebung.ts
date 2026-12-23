/** Pflichtwert aus der Umgebung. Fehlt er, laut scheitern (kein Ersatzwert). */
export function pflicht(name: string): string {
  const wert = process.env[name];
  if (!wert) {
    throw new Error(`${name} fehlt in der Umgebung`);
  }
  return wert;
}

/** Schema der App: kommt zur Laufzeit aus APP_SCHEMA, nie fest im Code (PROFIL.md). */
export function appSchema(): string {
  return pflicht("APP_SCHEMA");
}
