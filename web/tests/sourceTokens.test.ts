import { describe, expect, it } from "vitest";
import { tokenizeMarkdownSource, sourceTokenSignature, type SourceLine } from "../src/core/model/sourceTokens";

function joined(lines: SourceLine[]): string {
  return lines
    .map((line) => line.tokens.map((token) => token.text).join(""))
    .join("\n");
}

describe("markdown source tokens", () => {
  it("preserves every character of the source", () => {
    const samples = [
      "",
      "# Heading",
      "plain text",
      "# H1\n\nHello **bold** and *italic* with `code`.",
      "## H2\r\nno",
      "lines\n\n\nend",
      "```js\nconst x = '**not bold**';\n```\n# still heading",
      "unmatched ** and * and `",
      "underscore_word and __strong__",
      "  ## indented heading",
    ];
    for (const source of samples) {
      expect(joined(tokenizeMarkdownSource(source))).toBe(source);
    }
  });

  it("styles headings while keeping the hashes as mark tokens", () => {
    const lines = tokenizeMarkdownSource("# Title\n###### Six\n####### seven\n#NoSpace");
    expect(lines[0].headingLevel).toBe(1);
    expect(lines[0].tokens[0]).toEqual({ kind: "mark", text: "#" });
    expect(lines[1].headingLevel).toBe(6);
    expect(lines[2].headingLevel).toBeNull();
    expect(lines[3].headingLevel).toBeNull();
    const single = tokenizeMarkdownSource("#");
    expect(single[0].headingLevel).toBe(1);
    expect(single[0].tokens).toEqual([{ kind: "mark", text: "#" }]);
  });

  it("splits bold, italic, and inline code into text and visible markers", () => {
    const line = tokenizeMarkdownSource("a **bold** *it* `code` b")[0];
    expect(line.tokens).toEqual([
      { kind: "plain", text: "a " },
      { kind: "mark", text: "**" },
      { kind: "bold", text: "bold" },
      { kind: "mark", text: "**" },
      { kind: "plain", text: " " },
      { kind: "mark", text: "*" },
      { kind: "italic", text: "it" },
      { kind: "mark", text: "*" },
      { kind: "plain", text: " " },
      { kind: "mark", text: "`" },
      { kind: "code", text: "code" },
      { kind: "mark", text: "`" },
      { kind: "plain", text: " b" },
    ]);
  });

  it("keeps inline code content literal", () => {
    const line = tokenizeMarkdownSource("`**not bold** *not italic*`")[0];
    expect(line.tokens).toEqual([
      { kind: "mark", text: "`" },
      { kind: "code", text: "**not bold** *not italic*" },
      { kind: "mark", text: "`" },
    ]);
    const double = tokenizeMarkdownSource("``a ` b``")[0];
    expect(double.tokens).toEqual([
      { kind: "mark", text: "``" },
      { kind: "code", text: "a ` b" },
      { kind: "mark", text: "``" },
    ]);
  });

  it("keeps fenced code blocks plain", () => {
    const source = "```js\n# not heading\n**not bold**\n```\n# heading";
    const lines = tokenizeMarkdownSource(source);
    expect(lines[0].headingLevel).toBeNull();
    expect(lines[1].headingLevel).toBeNull();
    expect(lines[1].tokens).toEqual([{ kind: "plain", text: "# not heading" }]);
    expect(lines[2].tokens).toEqual([{ kind: "plain", text: "**not bold**" }]);
    expect(lines[4].headingLevel).toBe(1);
  });

  it("leaves unmatched or escaped delimiters as plain text", () => {
    for (const source of ["**open", "*open", "`open", "foo_bar_baz", "\\*not italic\\*", "**a*"]) {
      const tokens = tokenizeMarkdownSource(source)[0].tokens;
      expect(tokens.some((token) => token.kind === "bold" || token.kind === "italic" || token.kind === "code")).toBe(false);
      expect(joined(tokenizeMarkdownSource(source))).toBe(source);
    }
  });

  it("changes the signature when styling structure changes but not for plain typing", () => {
    const before = sourceTokenSignature(tokenizeMarkdownSource("**abc**"));
    const sameStyle = sourceTokenSignature(tokenizeMarkdownSource("**abcd**"));
    const closed = sourceTokenSignature(tokenizeMarkdownSource("**abcd** x"));
    const newLine = sourceTokenSignature(tokenizeMarkdownSource("**abcd**\nx"));
    expect(sameStyle).toBe(before);
    expect(closed).not.toBe(before);
    expect(newLine).not.toBe(closed);
  });
});
