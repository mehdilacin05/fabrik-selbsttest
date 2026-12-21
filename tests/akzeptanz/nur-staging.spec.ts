import { expect, test } from "../../e2e/fallback";

// Nur der echte Server zeigt TLS und HSTS: app-e2e lässt @nur-staging aus (ci.yml), staging-e2e fährt ihn.
test("@schritt-1 @nur-staging Testversion nur per https mit HSTS", async ({
  request,
  baseURL,
}) => {
  expect(baseURL ?? "").toMatch(/^https:/);
  const antwort = await request.get("/health");
  expect(antwort.headers()["strict-transport-security"]).toBeTruthy();
});
