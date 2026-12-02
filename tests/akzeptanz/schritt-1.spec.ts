import { expect, test } from "../../e2e/fallback";
import { neuerNutzer, notizAnlegen, notizenLesen } from "./hilfe";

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
