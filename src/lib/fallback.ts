const nutzungen = new Map<string, number>();

export async function mitFallback<T>(
  grund: string,
  fn: () => Promise<T> | T,
  ersatz: T | ((fehler: unknown) => T | Promise<T>),
): Promise<T> {
  if (!/^[a-z0-9]+(-[a-z0-9]+)*$/.test(grund)) {
    throw new Error(
      `mitFallback: ungültiger Grund "${grund}" (erlaubt: a-z, 0-9, "-")`,
    );
  }
  try {
    return await fn();
  } catch (fehler) {
    nutzungen.set(grund, (nutzungen.get(grund) ?? 0) + 1);
    const text = fehler instanceof Error ? fehler.message : String(fehler);
    console.warn(
      `FALLBACK ${grund} ${JSON.stringify({ fehler: text.slice(0, 300) })}`,
    );
    return typeof ersatz === "function"
      ? (ersatz as (f: unknown) => T | Promise<T>)(fehler)
      : ersatz;
  }
}

export function fallbackNutzungen(): Record<string, number> {
  return Object.fromEntries(nutzungen);
}

export function fallbackZuruecksetzen(): void {
  nutzungen.clear();
}
