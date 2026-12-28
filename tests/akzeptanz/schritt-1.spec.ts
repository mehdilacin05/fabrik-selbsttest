import { expect, test } from "../../e2e/fallback";
import { appName, neuerNutzer, notizAnlegen, notizenLesen } from "./hilfe";

test("@schritt-1 App und Test lesen dieselbe app.env", async ({ request }) => {
  const inhalt = await (await request.get("/health")).json();
  expect(inhalt.app).toBe(appName());
});

test("@schritt-1 Notizen sieht nur, wer sie angelegt hat", async ({ page }) => {
  const a = await neuerNutzer();
  const b = await neuerNutzer();
  const text = `notiz-${crypto.randomUUID()}`;
  await notizAnlegen(a, text);
  expect(await notizenLesen(a)).toContain(text);
  expect(await notizenLesen(b)).not.toContain(text);

  await page.goto("/");
  await expect(page.getByRole("heading", { name: "Selbsttest" })).toBeVisible();
});
