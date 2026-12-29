function normalizedLines(body: string): string[] {
  return body.replace(/\r\n/g, "\n").replace(/\r/g, "\n").split("\n");
}

function headingText(line: string): string | null {
  const chars = Array.from(line);
  let hashes = 0;
  while (hashes < chars.length && chars[hashes] === "#") hashes += 1;
  if (hashes < 1 || hashes > 6 || hashes >= chars.length) return null;
  if (!/\s/.test(chars[hashes])) return null;
  let text = chars.slice(hashes).join("").trim();
  while (text.endsWith("#")) {
    text = text.slice(0, -1).trim();
  }
  return text.length === 0 ? null : text;
}

function titleLineIndex(lines: string[]): number | null {
  for (let i = 0; i < lines.length; i++) {
    if (headingText(lines[i]) !== null) return i;
  }
  for (let i = 0; i < lines.length; i++) {
    if (lines[i].trim().length > 0) return i;
  }
  return null;
}

export function deriveTitle(body: string): string {
  const lines = normalizedLines(body);
  const idx = titleLineIndex(lines);
  if (idx === null) return "";
  const heading = headingText(lines[idx]);
  return heading !== null ? heading : lines[idx].trim();
}

export function displayTitle(body: string, storedTitle: string): string {
  const derived = deriveTitle(body);
  if (derived.length > 0) return derived;
  return storedTitle.length === 0 ? "(Untitled)" : storedTitle;
}

export function noteSnippet(body: string): string {
  const lines = normalizedLines(body);
  const titleIdx = titleLineIndex(lines);
  return lines
    .filter((line, index) => index !== titleIdx && line.trim().length > 0)
    .map((line) => line.trim())
    .join(" ");
}

export function titleForSave(body: string, existingTitle: string): string {
  const derived = deriveTitle(body);
  if (derived.length > 0) return derived;
  return existingTitle.length === 0 ? "Untitled" : existingTitle;
}
