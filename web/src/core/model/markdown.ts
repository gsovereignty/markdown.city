import MarkdownIt from "markdown-it";

const EXTERNAL_LINK = /^(https?:|mailto:)/i;

function createRenderer() {
  return new MarkdownIt({
    html: false,
    linkify: false,
    breaks: false,
    typographer: false,
    xhtmlOut: false,
  });
}

type MarkdownInstance = ReturnType<typeof createRenderer>;

function inertImageRule(instance: MarkdownInstance): void {
  // Inert image tokens: never emit <img> or any auto-fetched remote content.
  instance.renderer.rules.image = (tokens: any[], idx: number): string => {
    const token = tokens[idx];
    const alt = token.content || "";
    const src = token.attrGet("src") || "";
    const esc = instance.utils.escapeHtml;
    return '<span class="md-image-inert">[Image: ' + esc(alt) + (src ? " — " + esc(src) : "") + "]</span>";
  };
}

const md = createRenderer();

md.validateLink = (url: string): boolean => {
  const trimmed = url.trim();
  return EXTERNAL_LINK.test(trimmed);
};

inertImageRule(md);

// Unwrap any link that fails the scheme allowlist, and harden allowed external links.
md.core.ruler.push("mc_link_sanitize", (state: any) => {
  for (const block of state.tokens) {
    if (block.type !== "inline" || !block.children) continue;
    const children = block.children;
    const out: any[] = [];
    const disallowedStack: boolean[] = [];
    for (const child of children) {
      if (child.type === "link_open") {
        const href = child.attrGet("href") || "";
        const allowed = EXTERNAL_LINK.test(href.trim());
        if (!allowed) {
          disallowedStack.push(true);
          continue;
        }
        child.attrSet("target", "_blank");
        child.attrSet("rel", "noopener noreferrer");
        out.push(child);
      } else if (child.type === "link_close") {
        if (disallowedStack.length > 0) {
          disallowedStack.pop();
          continue;
        }
        out.push(child);
      } else {
        out.push(child);
      }
    }
    block.children = out;
  }
});

// --- Public document renderer (same image/HTML safety, plus hash routes and nostr: links) ---

const PUBLIC_INTERNAL_LINK = /^#\//;
const NOSTR_DOC_LINK = /^nostr:(naddr1[a-z0-9]+|nevent1[a-z0-9]+)$/i;

const mdPublic = createRenderer();

mdPublic.validateLink = (url: string): boolean => {
  const trimmed = url.trim();
  if (!trimmed) return false;
  if (EXTERNAL_LINK.test(trimmed)) return true;
  if (allowHashRouteHref(trimmed)) return true;
  return NOSTR_DOC_LINK.test(trimmed);
};

function allowHashRouteHref(href: string): boolean {
  return PUBLIC_INTERNAL_LINK.test(href);
}

mdPublic.normalizeLink = (url: string): string => url.trim();
mdPublic.normalizeLinkText = (url: string): string => url.trim();

inertImageRule(mdPublic);

mdPublic.core.ruler.push("mc_public_link_sanitize", (state: any) => {
  for (const block of state.tokens) {
    if (block.type !== "inline" || !block.children) continue;
    const children = block.children;
    const out: any[] = [];
    const unwrapStack: boolean[] = [];
    for (const child of children) {
      if (child.type === "link_open") {
        const href = String(child.attrGet("href") || "").trim();
        const nostrMatch = NOSTR_DOC_LINK.exec(href);
        if (nostrMatch) {
          const code = nostrMatch[1].toLowerCase();
          const route = code.startsWith("naddr1") ? "#/a/" + code : "#/e/" + code;
          child.attrSet("href", route);
          out.push(child);
        } else if (EXTERNAL_LINK.test(href)) {
          child.attrSet("href", href);
          child.attrSet("target", "_blank");
          child.attrSet("rel", "noopener noreferrer");
          out.push(child);
        } else if (allowHashRouteHref(href)) {
          child.attrSet("href", href);
          out.push(child);
        } else {
          unwrapStack.push(true);
          continue;
        }
      } else if (child.type === "link_close") {
        if (unwrapStack.length > 0) {
          unwrapStack.pop();
          continue;
        }
        out.push(child);
      } else {
        out.push(child);
      }
    }
    block.children = out;
  }
});

export function renderMarkdown(source: string): string {
  return md.render(source);
}

export function renderMarkdownInline(source: string): string {
  return md.renderInline(source);
}

export function parseMarkdownTokens(source: string): any[] {
  return md.parse(source, {});
}

export function parsePublicMarkdownTokens(source: string): any[] {
  return mdPublic.parse(source, {});
}

export function renderPublicMarkdown(source: string): string {
  return mdPublic.render(source);
}

export function publicLinkHref(rawHref: string): string | null {
  const href = rawHref.trim();
  if (!href) return null;
  const nostrMatch = NOSTR_DOC_LINK.exec(href);
  if (nostrMatch) {
    const code = nostrMatch[1].toLowerCase();
    return code.startsWith("naddr1") ? "#/a/" + code : "#/e/" + code;
  }
  if (EXTERNAL_LINK.test(href) || allowHashRouteHref(href)) return href;
  return null;
}
