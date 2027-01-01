export function readingTimeLabel(body: string): string | null {
  const trimmed = body.trim();
  if (!trimmed) return null;
  const words = trimmed.split(/\s+/).filter(Boolean).length;
  if (words === 0) return null;
  return Math.max(1, Math.ceil(words / 200)) + " min read";
}

export function languageLabel(code: string): string {
  const normalized = code.trim().toLowerCase();
  if (!normalized) return code;
  try {
    const names = new Intl.DisplayNames(["en"], { type: "language" });
    const name = names.of(normalized);
    if (name && name.toLowerCase() !== normalized) return name + " (" + normalized + ")";
  } catch {
    /* Intl.DisplayNames unavailable: show the code */
  }
  return code;
}

export function authorInitial(displayName: string | null | undefined): string | null {
  if (!displayName) return null;
  const trimmed = displayName.trim();
  if (!trimmed) return null;
  for (const ch of trimmed) {
    if (/[\p{L}\p{N}]/u.test(ch)) return ch.toUpperCase();
  }
  return null;
}
