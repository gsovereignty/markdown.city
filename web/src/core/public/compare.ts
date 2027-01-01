import type { Note } from "../types";
import type { PublicPublishMetadata, PublicPublishState } from "./publish";
import { normalizePublishMetadata, sanitizePublicSummary, sanitizePublicTags, sanitizePublicTitle } from "./publish";
import type { BlossomUrlOptions } from "./blossom";

// Local-only comparison between a note and its last published snapshot (P2-2).

export interface DiffLine {
  kind: "same" | "added" | "removed";
  text: string;
}

export interface PublishedDiffSummary {
  changed: boolean;
  changes: string[];
  diff: DiffLine[];
  addedLines: number;
  removedLines: number;
}

const MAX_DIFF_LINES = 400;

function splitLines(text: string): string[] {
  if (text === "") return [];
  return text.split("\n");
}

/** Line-based LCS diff capped for UI display; oversized bodies fall back to a block diff. */
export function diffLines(before: string, after: string): DiffLine[] {
  const a = splitLines(before);
  const b = splitLines(after);
  if (a.length > MAX_DIFF_LINES || b.length > MAX_DIFF_LINES) {
    return [
      ...a.map((text): DiffLine => ({ kind: "removed", text })),
      ...b.map((text): DiffLine => ({ kind: "added", text })),
    ];
  }
  const n = a.length;
  const m = b.length;
  const table: Uint32Array[] = [];
  for (let i = 0; i <= n; i++) table.push(new Uint32Array(m + 1));
  for (let i = n - 1; i >= 0; i--) {
    for (let j = m - 1; j >= 0; j--) {
      table[i][j] = a[i] === b[j] ? table[i + 1][j + 1] + 1 : Math.max(table[i + 1][j], table[i][j + 1]);
    }
  }
  const out: DiffLine[] = [];
  let i = 0;
  let j = 0;
  while (i < n && j < m) {
    if (a[i] === b[j]) {
      out.push({ kind: "same", text: a[i] });
      i++;
      j++;
    } else if (table[i + 1][j] >= table[i][j + 1]) {
      out.push({ kind: "removed", text: a[i] });
      i++;
    } else {
      out.push({ kind: "added", text: b[j] });
      j++;
    }
  }
  while (i < n) {
    out.push({ kind: "removed", text: a[i] });
    i++;
  }
  while (j < m) {
    out.push({ kind: "added", text: b[j] });
    j++;
  }
  return out;
}

function sameTags(a: string[], b: string[]): boolean {
  if (a.length !== b.length) return false;
  for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return false;
  return true;
}

/** Compares a local saved note + metadata against the stored last-published snapshot. */
export function comparePublishedState(
  state: PublicPublishState,
  note: Pick<Note, "title" | "body" | "tags">,
  metadataInput?: { summary?: string; image?: string; language?: string },
  options: BlossomUrlOptions = {},
): PublishedDiffSummary {
  const metadata: PublicPublishMetadata = metadataInput
    ? normalizePublishMetadata(metadataInput, options)
    : normalizePublishMetadata(state.metadata, options);
  const changes: string[] = [];
  if (sanitizePublicTitle(state.title) !== sanitizePublicTitle(note.title)) changes.push("title");
  if (state.body !== note.body) changes.push("body");
  if (!sameTags(sanitizePublicTags(state.tags), sanitizePublicTags(note.tags))) changes.push("tags");
  const previous = normalizePublishMetadata(state.metadata, options);
  if (sanitizePublicSummary(previous.summary) !== metadata.summary) changes.push("summary");
  if (previous.image !== metadata.image) changes.push("cover image");
  if (previous.language !== metadata.language) changes.push("language");
  const diff = diffLines(state.body, note.body);
  let addedLines = 0;
  let removedLines = 0;
  for (const line of diff) {
    if (line.kind === "added") addedLines++;
    else if (line.kind === "removed") removedLines++;
  }
  return { changed: changes.length > 0, changes, diff, addedLines, removedLines };
}
