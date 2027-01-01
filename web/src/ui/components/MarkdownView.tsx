import { createElement, useMemo, type ReactNode } from "react";
import { parseMarkdownTokens, parsePublicMarkdownTokens, publicLinkHref } from "../../core/model/markdown";
import { extractBlossomHash } from "../../core/public/blossom";
import { BlossomImageView } from "./BlossomImageView";

const ALLOWED_LINK = /^(https?:|mailto:)/i;
const INTERNAL_HASH_LINK = /^#\//;

type MarkdownVariant = "note" | "public";

export interface PublicMediaContext {
  authorPubkey: string;
  discoveryRelays: string[];
}

interface Frame {
  tag: string | null;
  props: Record<string, unknown>;
  children: ReactNode[];
}

function tagForOpenToken(type: string, token: any): { tag: string; props: Record<string, unknown> } {
  switch (type) {
    case "paragraph_open":
      return { tag: "p", props: {} };
    case "heading_open": {
      const level = token.tag && /^h[1-6]$/.test(token.tag) ? token.tag : "h2";
      return { tag: level, props: {} };
    }
    case "bullet_list_open":
      return { tag: "ul", props: {} };
    case "ordered_list_open": {
      const start = token.attrGet && token.attrGet("start");
      return { tag: "ol", props: start ? { start: Number(start) } : {} };
    }
    case "list_item_open":
      return { tag: "li", props: {} };
    case "blockquote_open":
      return { tag: "blockquote", props: {} };
    case "table_open":
      return { tag: "table", props: {} };
    case "thead_open":
      return { tag: "thead", props: {} };
    case "tbody_open":
      return { tag: "tbody", props: {} };
    case "tr_open":
      return { tag: "tr", props: {} };
    case "th_open":
      return { tag: "th", props: {} };
    case "td_open":
      return { tag: "td", props: {} };
    case "strong_open":
      return { tag: "strong", props: {} };
    case "em_open":
      return { tag: "em", props: {} };
    case "s_open":
      return { tag: "s", props: {} };
    default:
      return { tag: "div", props: {} };
  }
}

function linkPropsForHref(
  token: any,
  variant: MarkdownVariant,
): Record<string, unknown> | null {
  const rawHref = (token.attrGet && token.attrGet("href")) || "";
  if (typeof rawHref !== "string") return null;
  const href = rawHref.trim();
  if (variant === "public") {
    const resolved = publicLinkHref(href);
    if (resolved === null) return null;
    if (INTERNAL_HASH_LINK.test(resolved)) return { href: resolved };
    return { href: resolved, target: "_blank", rel: "noopener noreferrer" };
  }
  if (!ALLOWED_LINK.test(href)) return null;
  return { href, target: "_blank", rel: "noopener noreferrer" };
}

function renderInlineChildren(
  children: any[],
  keyPrefix: string,
  keyRef: { n: number },
  variant: MarkdownVariant,
  media?: PublicMediaContext,
): ReactNode[] {
  const root: Frame = { tag: null, props: {}, children: [] };
  const stack: Frame[] = [root];
  const nextKey = () => keyPrefix + "-" + keyRef.n++;

  const append = (node: ReactNode) => stack[stack.length - 1].children.push(node);
  const closeFrame = () => {
    if (stack.length <= 1) return;
    const frame = stack.pop()!;
    if (frame.tag === null) {
      for (const child of frame.children) append(child);
    } else {
      append(createElement(frame.tag, { ...frame.props, key: nextKey() }, ...frame.children));
    }
  };

  for (const token of children) {
    switch (token.type) {
      case "text":
        append(token.content);
        break;
      case "code_inline":
        append(createElement("code", { key: nextKey() }, token.content));
        break;
      case "softbreak":
        append("\n");
        break;
      case "hardbreak":
        append(createElement("br", { key: nextKey() }));
        break;
      case "strong_open":
      case "em_open":
      case "s_open": {
        const { tag, props } = tagForOpenToken(token.type, token);
        stack.push({ tag, props, children: [] });
        break;
      }
      case "strong_close":
      case "em_close":
      case "s_close":
        closeFrame();
        break;
      case "link_open": {
        const props = linkPropsForHref(token, variant);
        if (props) {
          stack.push({ tag: "a", props, children: [] });
        } else {
          stack.push({ tag: null, props: {}, children: [] });
        }
        break;
      }
      case "link_close":
        closeFrame();
        break;
      case "image": {
        const alt = token.content || "";
        const src = (token.attrGet && token.attrGet("src")) || "";
        if (variant === "public" && src && extractBlossomHash(src)) {
          append(
            createElement(BlossomImageView, {
              key: nextKey(),
              src,
              alt,
              authorPubkey: media?.authorPubkey,
              discoveryRelays: media?.discoveryRelays,
            }),
          );
          break;
        }
        append(
          createElement("span", { className: "md-image-inert", key: nextKey() }, "[Image: " + alt + (src ? " — " + src : "") + "]"),
        );
        break;
      }
      case "html_inline":
      case "html_block":
        append(token.content);
        break;
      default:
        if (token.children && Array.isArray(token.children)) {
          for (const node of renderInlineChildren(token.children, keyPrefix + "-" + keyRef.n, keyRef, variant, media)) {
            append(node);
          }
        } else if (typeof token.content === "string" && token.content) {
          append(token.content);
        }
    }
  }
  return root.children;
}

function renderTokens(tokens: any[], variant: MarkdownVariant, media?: PublicMediaContext): ReactNode[] {
  const root: Frame = { tag: null, props: {}, children: [] };
  const stack: Frame[] = [root];
  const keyRef = { n: 0 };
  const nextKey = () => "md-" + keyRef.n++;

  const append = (node: ReactNode) => stack[stack.length - 1].children.push(node);

  for (const token of tokens) {
    const type: string = token.type;
    if (type === "inline") {
      const nodes = renderInlineChildren(token.children ?? [], nextKey(), keyRef, variant, media);
      for (const node of nodes) append(node);
      continue;
    }
    if (type === "fence" || type === "code_block") {
      const cls = type === "fence" && token.info ? "language-" + String(token.info).trim().split(/\s+/)[0].replace(/[^a-zA-Z0-9_+-]/g, "") : undefined;
      append(
        createElement(
          "pre",
          { key: nextKey() },
          createElement("code", cls ? { className: cls } : null, token.content),
        ),
      );
      continue;
    }
    if (type === "hr") {
      append(createElement("hr", { key: nextKey() }));
      continue;
    }
    if (type === "html_block") {
      append(createElement("p", { key: nextKey(), className: "md-html-literal" }, token.content));
      continue;
    }
    if (type.endsWith("_close")) {
      if (stack.length > 1) {
        const frame = stack.pop()!;
        if (frame.tag === null) {
          for (const child of frame.children) append(child);
        } else {
          append(createElement(frame.tag, { ...frame.props, key: nextKey() }, ...frame.children));
        }
      }
      continue;
    }
    if (type.endsWith("_open")) {
      const { tag, props } = tagForOpenToken(type, token);
      stack.push({ tag, props, children: [] });
      continue;
    }
    if (typeof token.content === "string" && token.content) {
      append(token.content);
    }
  }
  while (stack.length > 1) {
    const frame = stack.pop()!;
    if (frame.tag !== null) append(createElement(frame.tag, { ...frame.props, key: nextKey() }, ...frame.children));
  }
  return root.children;
}

export function MarkdownView({
  source,
  className,
  variant = "note",
  media,
}: {
  source: string;
  className?: string;
  variant?: MarkdownVariant;
  media?: PublicMediaContext;
}) {
  const tokens = useMemo(
    () => (variant === "public" ? parsePublicMarkdownTokens(source) : parseMarkdownTokens(source)),
    [source, variant],
  );
  const mediaKey = media ? media.authorPubkey + "\n" + media.discoveryRelays.join("\n") : "";
  const nodes = useMemo(() => renderTokens(tokens, variant, media), [tokens, variant, mediaKey]);
  return <div className={"markdown-body" + (className ? " " + className : "")}>{nodes}</div>;
}
