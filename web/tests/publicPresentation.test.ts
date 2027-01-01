import { afterEach, describe, expect, it, vi } from "vitest";
import { authorInitial, languageLabel, readingTimeLabel } from "../src/ui/public/format";

afterEach(() => {
  vi.unstubAllGlobals();
});

describe("readingTimeLabel", () => {
  it("returns null for empty or whitespace-only bodies", () => {
    expect(readingTimeLabel("")).toBeNull();
    expect(readingTimeLabel("   \n\t  ")).toBeNull();
  });

  it("counts whitespace-separated words with a one-minute minimum", () => {
    expect(readingTimeLabel("hello")).toBe("1 min read");
    expect(readingTimeLabel(Array.from({ length: 200 }, () => "word").join(" "))).toBe("1 min read");
    expect(readingTimeLabel(Array.from({ length: 201 }, () => "word").join(" "))).toBe("2 min read");
  });

  it("handles multiple spaces, tabs, and newlines deterministically", () => {
    const spaced = "one    two\nthree\t\tfour";
    expect(readingTimeLabel(spaced)).toBe("1 min read");
    const words = Array.from({ length: 401 }, () => "word").join("  \n ");
    expect(readingTimeLabel(words)).toBe("3 min read");
  });
});

describe("languageLabel", () => {
  it("returns the localized language name with the raw code", () => {
    expect(languageLabel("en")).toBe("English (en)");
    expect(languageLabel(" EN ")).toBe("English (en)");
  });

  it("falls back to the original value for empty or invalid codes without throwing", () => {
    expect(languageLabel("")).toBe("");
    expect(() => languageLabel("not a language")).not.toThrow();
    expect(languageLabel("not a language")).toBe("not a language");
  });

  it("falls back safely when Intl.DisplayNames is unavailable or throws", () => {
    vi.stubGlobal("Intl", {});
    expect(languageLabel("en")).toBe("en");

    vi.stubGlobal("Intl", {
      DisplayNames: function DisplayNames() {
        throw new Error("unavailable");
      },
    });
    expect(languageLabel("en")).toBe("en");
  });
});

describe("authorInitial", () => {
  it("returns the first letter of a display name", () => {
    expect(authorInitial("Photo Author")).toBe("P");
    expect(authorInitial("gsovereignty")).toBe("G");
  });

  it("skips leading punctuation and whitespace and handles Unicode", () => {
    expect(authorInitial("  ...Ada Lovelace")).toBe("A");
    expect(authorInitial("Émile Zola")).toBe("É");
    expect(authorInitial("🚀 Ada")).toBe("A");
  });

  it("returns null for empty, punctuation-only, or missing names", () => {
    expect(authorInitial("")).toBeNull();
    expect(authorInitial("   ")).toBeNull();
    expect(authorInitial("... --- !!!")).toBeNull();
    expect(authorInitial(null)).toBeNull();
    expect(authorInitial(undefined)).toBeNull();
  });
});
