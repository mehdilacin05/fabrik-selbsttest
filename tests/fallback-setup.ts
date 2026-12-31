import { afterEach, beforeEach } from "vitest";
import { fallbackNutzungen, fallbackZuruecksetzen } from "../src/lib/fallback";

let erlaubt = new Set<string>();

export function erlaubeFallback(grund: string): void {
  erlaubt.add(grund);
}

beforeEach(() => {
  erlaubt = new Set();
  fallbackZuruecksetzen();
});

afterEach(() => {
  const benutzt = Object.keys(fallbackNutzungen());
  const unerwartet = benutzt.filter((g) => !erlaubt.has(g));
  const ungenutzt = [...erlaubt].filter((g) => !benutzt.includes(g));
  if (unerwartet.length > 0) {
    throw new Error(
      `Unerwarteter Fallback: ${unerwartet.join(", ")}. Ursache beheben oder Test mit erlaubeFallback('<grund>') schreiben.`,
    );
  }
  if (ungenutzt.length > 0) {
    throw new Error(
      `erlaubeFallback(${ungenutzt.join(", ")}): Fallback wurde nicht ausgelöst. Der Test muss den Fehler erzwingen.`,
    );
  }
});
