export type SourceTokenKind = "plain" | "bold" | "italic" | "code" | "mark";

export interface SourceToken {
  kind: SourceTokenKind;
  text: string;
}

export interface SourceLine {
  headingLevel: number | null;
  tokens: SourceToken[];
}

function tokenizeInline(text: string): SourceToken[] {
  const tokens: SourceToken[] = [];
  let plain = "";
  const flushPlain = () => {
    if (plain.length > 0) {
      tokens.push({ kind: "plain", text: plain });
      plain = "";
    }
  };

  let i = 0;
  while (i < text.length) {
    const ch = text[i];

    // Backslash escapes keep the escaped character and the backslash as plain source.
    if (ch === "\\" && i + 1 < text.length && /[\\`*_{}[\]()#+\-.!]/.test(text[i + 1])) {
      plain += ch + text[i + 1];
      i += 2;
      continue;
    }

    if (ch === "`") {
      let run = 1;
      while (i + run < text.length && text[i + run] === "`") run += 1;
      const delimiter = "`".repeat(run);
      let close = -1;
      let search = i + run;
      while (search < text.length) {
        const idx = text.indexOf("`", search);
        if (idx === -1) break;
        let closeRun = 1;
        while (idx + closeRun < text.length && text[idx + closeRun] === "`") closeRun += 1;
        if (closeRun === run) {
          close = idx;
          break;
        }
        search = idx + closeRun;
      }
      if (close !== -1) {
        const content = text.slice(i + run, close);
        if (content.length > 0) {
          flushPlain();
          tokens.push({ kind: "mark", text: delimiter });
          tokens.push({ kind: "code", text: content });
          tokens.push({ kind: "mark", text: delimiter });
          i = close + run;
          continue;
        }
      }
      plain += delimiter;
      i += run;
      continue;
    }

    if (text.startsWith("**", i) || text.startsWith("__", i)) {
      const delim = text.slice(i, i + 2);
      const before = i === 0 ? "" : text[i - 1];
      const canOpen = delim === "**" || !/[A-Za-z0-9]/.test(before);
      const close = canOpen ? text.indexOf(delim, i + 2) : -1;
      if (close > i + 2) {
        const content = text.slice(i + 2, close);
        const after = close + 2 < text.length ? text[close + 2] : "";
        const validClose = delim === "**" || !/[A-Za-z0-9]/.test(after);
        if (validClose && content.trim().length > 0) {
          flushPlain();
          tokens.push({ kind: "mark", text: delim });
          tokens.push({ kind: "bold", text: content });
          tokens.push({ kind: "mark", text: delim });
          i = close + 2;
          continue;
        }
      }
      plain += delim;
      i += 2;
      continue;
    }

    if (ch === "*" || ch === "_") {
      const delim = ch;
      const before = i === 0 ? "" : text[i - 1];
      const canOpen = delim === "*" || !/[A-Za-z0-9]/.test(before);
      if (canOpen && i + 1 < text.length && !/\s/.test(text[i + 1]) && text[i + 1] !== delim) {
        let close = -1;
        for (let j = i + 1; j < text.length; j += 1) {
          if (text[j] === "\\" && j + 1 < text.length) {
            j += 1;
            continue;
          }
          if (text[j] !== delim) continue;
          if (/\s/.test(text[j - 1])) continue;
          if (j === i + 1) continue;
          if (delim === "_" && j + 1 < text.length && /[A-Za-z0-9]/.test(text[j + 1])) continue;
          close = j;
          break;
        }
        if (close !== -1) {
          const content = text.slice(i + 1, close);
          if (content.trim().length > 0) {
            flushPlain();
            tokens.push({ kind: "mark", text: delim });
            tokens.push({ kind: "italic", text: content });
            tokens.push({ kind: "mark", text: delim });
            i = close + 1;
            continue;
          }
        }
      }
      plain += ch;
      i += 1;
      continue;
    }

    plain += ch;
    i += 1;
  }

  flushPlain();
  return tokens;
}

/**
 * Tokenizes Markdown source without dropping or normalizing any characters:
 * joining every token's text (and line breaks) always reproduces the input.
 * Only ATX headings, bold, italic, and inline code are highlighted in source edit mode;
 * fenced code blocks are kept plain so their contents are not mis-styled.
 */
export function tokenizeMarkdownSource(source: string): SourceLine[] {
  const lines = source.split("\n");
  const out: SourceLine[] = [];
  let fence: { char: string; length: number } | null = null;

  for (const line of lines) {
    const fenceMatch = /^( {0,3})(`{3,}|~{3,})(.*)$/.exec(line);
    if (fence) {
      if (
        fenceMatch &&
        fenceMatch[2][0] === fence.char &&
        fenceMatch[2].length >= fence.length &&
        fenceMatch[3].trim() === ""
      ) {
        fence = null;
      }
      out.push({ headingLevel: null, tokens: line.length > 0 ? [{ kind: "plain", text: line }] : [] });
      continue;
    }
    if (fenceMatch) {
      fence = { char: fenceMatch[2][0], length: fenceMatch[2].length };
      out.push({ headingLevel: null, tokens: line.length > 0 ? [{ kind: "plain", text: line }] : [] });
      continue;
    }

    const headingMatch = /^( {0,3})(#{1,6})(?=[ \t]|$)/.exec(line);
    if (headingMatch) {
      const level = headingMatch[2].length;
      const markerText = headingMatch[1] + headingMatch[2];
      const rest = line.slice(markerText.length);
      const tokens: SourceToken[] = [{ kind: "mark", text: markerText }];
      const restTokens = tokenizeInline(rest);
      for (const token of restTokens) tokens.push(token);
      out.push({ headingLevel: level, tokens });
      continue;
    }

    out.push({ headingLevel: null, tokens: tokenizeInline(line) });
  }

  return out;
}

export function sourceTokenSignature(lines: SourceLine[]): string {
  return lines
    .map((line) => {
      const prefix = line.headingLevel === null ? "" : "h" + line.headingLevel + ":";
      return prefix + line.tokens.map((token) => token.kind).join(",");
    })
    .join("\u0002");
}
