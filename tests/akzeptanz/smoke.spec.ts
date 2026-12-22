import { expect, test } from "../../e2e/fallback";

// Rauchtest für Staging: nur /health (echte Anmeldung ist dort nicht automatisierbar).
test("@schritt-1 @smoke /health meldet ok und revision", async ({
  request,
}) => {
  const antwort = await request.get("/health");
  expect(antwort.status()).toBe(200);
  const inhalt = await antwort.json();
  expect(inhalt.status).toBe("ok");
  expect(inhalt.revision).toBeTruthy();
});
