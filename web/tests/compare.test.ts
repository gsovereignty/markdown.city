import { describe, expect, it } from "vitest";
import { comparePublishedState, diffLines } from "../src/core/public/compare";
import type { PublicPublishState } from "../src/core/public/publish";

const STATE: PublicPublishState = {
  eventId: "a".repeat(64),
  d: "0f8fad5b-d9cb-469f-a165-70867728950e",
  createdAt: 1000,
  publishedAt: 900,
  naddr: "naddr1test",
  relayHints: ["wss://relay.example"],
  relays: [{ relay: "wss://relay.example", ok: true, error: null }],
  media: [],
  eventJson: "{}",
  title: "Launch Notes",
  body: "# Launch Notes\n\nHello **Nostr**.\n",
  tags: ["markdown", "nostr"],
  metadata: { summary: "A summary", image: "", language: "en" },
  publishedLocallyAt: 1000000,
};

describe("line diff", () => {
  it("tracks added, removed, and unchanged lines", () => {
    const diff = diffLines("a\nb\nc", "a\nB\nc\nd");
    expect(diff.filter((line) => line.kind === "same").map((line) => line.text)).toEqual(["a", "c"]);
    expect(diff.some((line) => line.kind === "removed" && line.text === "b")).toBe(true);
    expect(diff.some((line) => line.kind === "added" && line.text === "B")).toBe(true);
    expect(diff.some((line) => line.kind === "added" && line.text === "d")).toBe(true);
    expect(diff).toHaveLength(5);
  });

  it("handles empty inputs and falls back to a block diff for huge bodies", () => {
    expect(diffLines("", "")).toEqual([]);
    expect(diffLines("", "x")).toEqual([{ kind: "added", text: "x" }]);
    expect(diffLines("x", "")).toEqual([{ kind: "removed", text: "x" }]);
    const bigA = Array.from({ length: 401 }, (_, i) => "a" + i).join("\n");
    const bigB = Array.from({ length: 401 }, (_, i) => "b" + i).join("\n");
    const diff = diffLines(bigA, bigB);
    expect(diff).toHaveLength(802);
    expect(diff.every((line) => line.kind === "removed" || line.kind === "added")).toBe(true);
  });
});

describe("comparePublishedState", () => {
  const note = { title: "Launch Notes", body: STATE.body, tags: ["markdown", "nostr"] };

  it("reports no changes for identical normalized content and metadata", () => {
    const result = comparePublishedState(STATE, note);
    expect(result.changed).toBe(false);
    expect(result.changes).toEqual([]);
    expect(result.addedLines).toBe(0);
    expect(result.removedLines).toBe(0);
    expect(comparePublishedState(STATE, { ...note, title: "  Launch\tNotes  " }).changed).toBe(false);
    expect(comparePublishedState(STATE, { ...note, tags: ["  markdown  ", "nostr", "nostr"] }).changed).toBe(false);
  });

  it("detects body, title, tags, and metadata differences with line counts", () => {
    const bodyChanged = comparePublishedState(STATE, { ...note, body: STATE.body + "New line\n" });
    expect(bodyChanged.changed).toBe(true);
    expect(bodyChanged.changes).toEqual(["body"]);
    expect(bodyChanged.addedLines).toBe(1);
    expect(bodyChanged.removedLines).toBe(0);

    const all = comparePublishedState(
      STATE,
      { ...note, title: "Renamed", tags: ["other"] },
      { summary: "New summary", image: "https://cdn.example/" + "ab".repeat(32) + ".png", language: "fr" },
    );
    expect(all.changed).toBe(true);
    expect(all.changes).toEqual(["title", "tags", "summary", "cover image", "language"]);
  });

  it("treats absent and empty optional metadata as equivalent", () => {
    const emptyState = { ...STATE, metadata: { summary: "", image: "", language: "" } };
    expect(comparePublishedState(emptyState, note, { summary: "", image: "", language: "" }).changed).toBe(false);
  });
});
