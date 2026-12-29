import type { Note } from "../types";

export function searchNotes(notes: Note[], query: string): Note[] {
  const q = query.trim();
  if (q.length === 0) return notes;
  const needle = q.toLowerCase();
  const tagNeedle = needle.startsWith("#") ? needle.slice(1) : needle;
  return notes.filter((n) => {
    const title = n.title.toLowerCase();
    const body = n.body.toLowerCase();
    if (title.includes(needle) || body.includes(needle)) return true;
    if (tagNeedle.length === 0) return false;
    return n.tags.some((t) => t.toLowerCase().includes(tagNeedle));
  });
}

export function parseCommaTags(text: string): string[] {
  return text
    .split(",")
    .map((t) => t.trim())
    .filter((t) => t.length > 0);
}
