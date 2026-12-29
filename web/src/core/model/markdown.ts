import MarkdownIt from "markdown-it";

const md = new MarkdownIt({
  html: false,
  linkify: false,
  breaks: false,
  typographer: false,
  xhtmlOut: false,
});

md.validateLink = (url: string): boolean => {
  const trimmed = url.trim();
  return /^(https?:|mailto:)/i.test(trimmed);
};

// Inert image tokens: never emit <img> or any auto-fetched remote content.
md.renderer.rules.image = (tokens: any[], idx: number): string => {
  const token = tokens[idx];
  const alt = token.content || "";
  const src = token.attrGet("src") || "";
  const esc = md.utils.escapeHtml;
  return '<span class="md-image-inert">[Image: ' + esc(alt) + (src ? " — " + esc(src) : "") + "]</span>";
};

// Unwrap any link that fails the scheme allowlist, and harden allowed external links.
md.core.ruler.push("mc_link_sanitize", (state: any) => {
  for (const block of state.tokens) {
    if (block.type !== "inline" || !block.children) continue;
    const children = block.children;
    const out: any[] = [];
    let skipLinkClose = 0;
    const disallowedStack: boolean[] = [];
    for (const child of children) {
      if (child.type === "link_open") {
        const href = child.attrGet("href") || "";
        const allowed = /^(https?:|mailto:)/i.test(href.trim());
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
    void skipLinkClose;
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
