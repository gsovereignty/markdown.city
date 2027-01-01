import {
  forwardRef,
  useCallback,
  useEffect,
  useImperativeHandle,
  useLayoutEffect,
  useRef,
  type ClipboardEvent,
  type DragEvent,
  type KeyboardEvent,
} from "react";
import { tokenizeMarkdownSource, type SourceLine, type SourceToken } from "../../core/model/sourceTokens";

export interface MarkdownSourceEditorProps {
  id: string;
  value: string;
  onChange: (value: string) => void;
  ariaLabel: string;
  placeholder?: string;
  onImageFile?: (file: File) => void;
}

export interface MarkdownSourceEditorHandle {
  focusEnd(): void;
  insertText(text: string): void;
}

interface CaretPosition {
  line: number;
  column: number;
}

interface SelectionLineCol {
  start: CaretPosition;
  end: CaretPosition;
}

interface StyleRun {
  start: number;
  end: number;
  cls: string;
}

function isBlockElement(node: Node): boolean {
  return node.nodeType === Node.ELEMENT_NODE && /^(DIV|P|LI)$/.test((node as Element).tagName);
}

function tokenClassNames(line: SourceLine, token: SourceToken): string {
  const classes: string[] = [];
  if (line.headingLevel !== null) {
    classes.push("md-src-heading", "md-src-h" + line.headingLevel);
  }
  if (token.kind === "bold") classes.push("md-src-bold");
  else if (token.kind === "italic") classes.push("md-src-italic");
  else if (token.kind === "code") classes.push("md-src-inline-code");
  else if (token.kind === "mark") classes.push("md-src-mark");
  return classes.join(" ");
}

function renderInto(root: HTMLElement, lines: SourceLine[]): void {
  if (lines.length === 1 && lines[0].headingLevel === null && lines[0].tokens.length === 0) {
    root.replaceChildren();
    return;
  }
  const lineEls: HTMLElement[] = [];
  for (const line of lines) {
    const lineEl = document.createElement("div");
    lineEl.className = "md-src-line";
    if (line.tokens.length === 0) {
      lineEl.appendChild(document.createElement("br"));
    } else {
      for (const token of line.tokens) {
        const cls = tokenClassNames(line, token);
        if (cls) {
          const span = document.createElement("span");
          span.className = cls;
          span.textContent = token.text;
          lineEl.appendChild(span);
        } else {
          lineEl.appendChild(document.createTextNode(token.text));
        }
      }
    }
    lineEls.push(lineEl);
  }
  root.replaceChildren(...lineEls);
}

function serializeNodeContent(node: Node): string {
  if (node.nodeType === Node.TEXT_NODE) return (node as Text).data;
  if (node.nodeType === Node.ELEMENT_NODE && (node as Element).tagName === "BR") return "\n";
  if (node.nodeType !== Node.ELEMENT_NODE && node.nodeType !== Node.DOCUMENT_FRAGMENT_NODE) return "";
  let out = "";
  for (const child of Array.from(node.childNodes)) out += serializeNodeContent(child);
  return out;
}

function nodeHasText(node: Node): boolean {
  if (node.nodeType === Node.TEXT_NODE) return (node as Text).data.length > 0;
  for (const child of Array.from(node.childNodes)) {
    if (nodeHasText(child)) return true;
  }
  return false;
}

function serializeLineContent(node: Node): string {
  if (node.nodeType === Node.ELEMENT_NODE) {
    const el = node as HTMLElement;
    if (el.tagName === "BR") return "\n";
    if (!nodeHasText(el)) return "";
    const children = Array.from(el.childNodes);
    if (children.length === 1 && children[0].nodeName === "BR") return "";
    let out = "";
    for (const child of children) out += serializeNodeContent(child);
    return out;
  }
  return serializeNodeContent(node);
}

function serializeEditable(root: HTMLElement): string {
  const children = Array.from(root.childNodes);
  if (children.length === 0) return "";
  const hasBlocks = children.some(isBlockElement);
  if (hasBlocks) {
    const lines: string[] = [];
    let inline = "";
    const flushInline = () => {
      if (inline.length > 0) {
        lines.push(inline);
        inline = "";
      }
    };
    for (const child of children) {
      if (isBlockElement(child)) {
        flushInline();
        lines.push(serializeLineContent(child));
      } else {
        const text = serializeNodeContent(child);
        if (text.length > 0) inline += text;
      }
    }
    flushInline();
    return lines.join("\n").replace(/\u00a0/g, " ");
  }
  return children
    .map((child) => serializeNodeContent(child))
    .join("")
    .replace(/\u00a0/g, " ");
}

function appendRun(runs: StyleRun[], start: number, end: number, cls: string): void {
  if (!cls || end <= start) return;
  const last = runs[runs.length - 1];
  if (last && last.cls === cls && last.end === start) {
    last.end = end;
    return;
  }
  runs.push({ start, end, cls });
}

function expectedStyleRuns(lines: SourceLine[]): StyleRun[] {
  const runs: StyleRun[] = [];
  let pos = 0;
  for (let lineIndex = 0; lineIndex < lines.length; lineIndex += 1) {
    const line = lines[lineIndex];
    for (const token of line.tokens) {
      const cls = tokenClassNames(line, token);
      appendRun(runs, pos, pos + token.text.length, cls);
      pos += token.text.length;
    }
    if (lineIndex < lines.length - 1) pos += 1;
  }
  return runs;
}

function walkCanonical(node: Node, inherited: string, runs: StyleRun[], state: { pos: number }): boolean {
  if (node.nodeType === Node.TEXT_NODE) {
    const data = (node as Text).data;
    if (data.includes("\n")) return false;
    appendRun(runs, state.pos, state.pos + data.length, inherited);
    state.pos += data.length;
    return true;
  }
  if (node.nodeType !== Node.ELEMENT_NODE) return false;
  const el = node as HTMLElement;
  if (el.tagName === "BR") return false;
  if (el.tagName !== "SPAN") return false;
  const own = (el.className || "").trim();
  if (!own) return false;
  const cls = inherited && own ? inherited + " " + own : own || inherited;
  for (const child of Array.from(el.childNodes)) {
    if (!walkCanonical(child, cls, runs, state)) return false;
  }
  return true;
}

function actualStyleRuns(root: HTMLElement): StyleRun[] | null {
  const children = Array.from(root.childNodes);
  if (children.length === 0) return [];
  for (const child of children) {
    if (
      child.nodeType !== Node.ELEMENT_NODE ||
      !isBlockElement(child) ||
      !(child as HTMLElement).classList.contains("md-src-line")
    ) {
      return null;
    }
  }
  const runs: StyleRun[] = [];
  const state = { pos: 0 };
  for (let i = 0; i < children.length; i += 1) {
    const lineEl = children[i] as HTMLElement;
    const lineChildren = Array.from(lineEl.childNodes);
    if (!(lineChildren.length === 1 && lineChildren[0].nodeName === "BR")) {
      for (const child of lineChildren) {
        if (!walkCanonical(child, "", runs, state)) return null;
      }
    }
    if (i < children.length - 1) state.pos += 1;
  }
  return runs;
}

function stylesMatch(root: HTMLElement, lines: SourceLine[]): boolean {
  const actual = actualStyleRuns(root);
  if (!actual) return false;
  const expected = expectedStyleRuns(lines);
  if (actual.length !== expected.length) return false;
  for (let i = 0; i < expected.length; i += 1) {
    const a = actual[i];
    const e = expected[i];
    if (a.start !== e.start || a.end !== e.end || a.cls !== e.cls) return false;
  }
  return true;
}

function serializeRangePrefix(container: Node, node: Node, offset: number): string | null {
  try {
    const range = document.createRange();
    range.selectNodeContents(container);
    range.setEnd(node, offset);
    return serializeNodeContent(range.cloneContents());
  } catch {
    return null;
  }
}

function lineColFromPrefix(prefix: string, baseLine: number): CaretPosition {
  const parts = prefix.split("\n");
  return { line: baseLine + parts.length - 1, column: parts[parts.length - 1].length };
}

function getLineColForPoint(root: HTMLElement, node: Node, offset: number): CaretPosition | null {
  const children = Array.from(root.childNodes);
  if (children.length === 0) return node === root ? { line: 0, column: 0 } : null;

  if (node === root) {
    if (!children.some(isBlockElement)) {
      const prefix = serializeRangePrefix(root, root, offset);
      return prefix === null ? null : lineColFromPrefix(prefix, 0);
    }
    const index = Math.min(Math.max(offset, 0), children.length);
    if (index === 0) return { line: 0, column: 0 };
    const previous = children[index - 1];
    const content = isBlockElement(previous) ? serializeLineContent(previous) : serializeNodeContent(previous);
    return { line: index - 1, column: content.length };
  }

  let current: Node | null = node;
  while (current && current.parentNode !== root) current = current.parentNode;
  if (!current) return null;
  const childIndex = (children as Node[]).indexOf(current);
  if (childIndex < 0) return null;

  if (!children.some(isBlockElement)) {
    const prefix = serializeRangePrefix(root, node, offset);
    return prefix === null ? null : lineColFromPrefix(prefix, 0);
  }

  if (current.nodeType === Node.ELEMENT_NODE) {
    const lineEl = current as HTMLElement;
    const lineChildren = Array.from(lineEl.childNodes);
    if (lineChildren.length === 0) return { line: childIndex, column: 0 };
    if (lineChildren.length === 1 && lineChildren[0].nodeName === "BR") {
      return { line: childIndex, column: 0 };
    }
  }

  let prefix: string | null;
  if (current.nodeType === Node.TEXT_NODE) {
    if (node !== current) return null;
    prefix = (current as Text).data.slice(0, offset);
  } else {
    prefix = serializeRangePrefix(current, node, offset);
  }
  return prefix === null ? null : lineColFromPrefix(prefix, childIndex);
}

function getSelectionLineCol(root: HTMLElement): SelectionLineCol | null {
  const sel = window.getSelection();
  if (!sel || sel.rangeCount === 0) return null;
  const range = sel.getRangeAt(0);
  if (!root.contains(range.startContainer) || !root.contains(range.endContainer)) return null;
  const start = getLineColForPoint(root, range.startContainer, range.startOffset);
  const end = getLineColForPoint(root, range.endContainer, range.endOffset);
  if (!start || !end) return null;
  const ordered =
    start.line < end.line || (start.line === end.line && start.column <= end.column);
  return ordered ? { start, end } : { start: end, end: start };
}

function positionForLineCol(root: HTMLElement, pos: CaretPosition): { node: Node; offset: number } {
  const lines = Array.from(root.childNodes);
  if (lines.length === 0) return { node: root, offset: 0 };
  const lineIndex = Math.min(Math.max(pos.line, 0), lines.length - 1);
  const lineNode = lines[lineIndex];
  if (lineNode.nodeType === Node.TEXT_NODE) {
    return { node: lineNode, offset: Math.min(Math.max(pos.column, 0), (lineNode as Text).data.length) };
  }
  if (lineNode.nodeType !== Node.ELEMENT_NODE) return { node: root, offset: 0 };
  const lineEl = lineNode as HTMLElement;
  const lineChildren = Array.from(lineEl.childNodes);
  if (lineChildren.length === 0) return { node: lineEl, offset: 0 };
  if (lineChildren.length === 1 && lineChildren[0].nodeName === "BR") return { node: lineEl, offset: 0 };

  let remaining = Math.max(pos.column, 0);
  const walker = document.createTreeWalker(lineEl, NodeFilter.SHOW_TEXT);
  let last: Text | null = null;
  let node = walker.nextNode();
  while (node) {
    const text = node as Text;
    const len = text.data.length;
    if (remaining <= len) return { node: text, offset: remaining };
    remaining -= len;
    last = text;
    node = walker.nextNode();
  }
  if (last) return { node: last, offset: last.data.length };
  return { node: lineEl, offset: 0 };
}

function restoreSelection(root: HTMLElement, selection: SelectionLineCol): void {
  const sel = window.getSelection();
  if (!sel) return;
  try {
    const startPos = positionForLineCol(root, selection.start);
    const endPos = positionForLineCol(root, selection.end);
    const range = document.createRange();
    range.setStart(startPos.node, startPos.offset);
    range.setEnd(endPos.node, endPos.offset);
    sel.removeAllRanges();
    sel.addRange(range);
  } catch {
    /* selection can be unavailable while focus is changing */
  }
}

function lineContentLength(lineNode: Node): number {
  if (isBlockElement(lineNode)) return serializeLineContent(lineNode).length;
  return serializeNodeContent(lineNode).length;
}

function lineIsEmptyPlaceholder(node: Node): node is HTMLElement {
  return (
    node.nodeType === Node.ELEMENT_NODE &&
    isBlockElement(node) &&
    (node as HTMLElement).classList.contains("md-src-line") &&
    (node.childNodes.length === 0 ||
      (node.childNodes.length === 1 && node.firstChild?.nodeName === "BR"))
  );
}

function normalizeCollapsedRange(root: HTMLElement, range: Range): void {
  if (!range.collapsed || range.startContainer !== root) return;
  const children = Array.from(root.childNodes);
  if (children.length === 0) {
    const line = document.createElement("div");
    line.className = "md-src-line";
    root.appendChild(line);
    range.setStart(line, 0);
    range.collapse(true);
    return;
  }
  if (range.startOffset === 0) {
    const first = children[0];
    if (first.nodeType === Node.TEXT_NODE) {
      range.setStart(first, 0);
    } else {
      range.setStart(first, 0);
    }
    range.collapse(true);
    return;
  }
  const index = Math.min(range.startOffset, children.length) - 1;
  const previous = children[index];
  if (lineIsEmptyPlaceholder(previous)) {
    range.setStart(previous, 0);
  } else if (previous.nodeType === Node.TEXT_NODE) {
    range.setStart(previous, (previous as Text).data.length);
  } else {
    range.selectNodeContents(previous);
    range.collapse(false);
  }
  range.collapse(true);
}

function insertTextAtSelection(root: HTMLElement, text: string): boolean {
  const sel = window.getSelection();
  if (!sel || sel.rangeCount === 0) return false;
  const range = sel.getRangeAt(0);
  if (!root.contains(range.commonAncestorContainer)) return false;

  if (!range.collapsed) {
    range.deleteContents();
    range.collapse(true);
  }
  normalizeCollapsedRange(root, range);

  let current: Node | null = range.startContainer;
  if (current !== root) {
    while (current && current !== root && current.parentNode !== root) current = current.parentNode;
    if (current && lineIsEmptyPlaceholder(current)) {
      if (current.firstChild) current.removeChild(current.firstChild);
      range.setStart(current, 0);
      range.collapse(true);
    }
  } else {
    normalizeCollapsedRange(root, range);
  }

  const node = document.createTextNode(text);
  range.insertNode(node);
  const after = document.createRange();
  after.setStart(node, node.data.length);
  after.collapse(true);
  sel.removeAllRanges();
  sel.addRange(after);
  return true;
}

export const MarkdownSourceEditor = forwardRef<MarkdownSourceEditorHandle, MarkdownSourceEditorProps>(
  function MarkdownSourceEditor({ id, value, onChange, ariaLabel, placeholder, onImageFile }, ref) {
    const rootRef = useRef<HTMLDivElement>(null);
    const lastValueRef = useRef(value);
    const composingRef = useRef(false);

    const rebuild = useCallback((source: string, selection: SelectionLineCol | null) => {
      const root = rootRef.current;
      if (!root) return;
      renderInto(root, tokenizeMarkdownSource(source));
      if (selection && document.activeElement === root) restoreSelection(root, selection);
    }, []);

    useLayoutEffect(() => {
      const root = rootRef.current;
      if (!root) return;
      const current = serializeEditable(root);
      if (current === value) {
        if (value === "" && root.childNodes.length > 0) {
          root.replaceChildren();
          if (document.activeElement === root) {
            restoreSelection(root, { start: { line: 0, column: 0 }, end: { line: 0, column: 0 } });
          }
        }
        lastValueRef.current = value;
        return;
      }
      const active = document.activeElement === root;
      const selection = active ? getSelectionLineCol(root) : null;
      rebuild(value, active ? selection : null);
      lastValueRef.current = value;
    }, [value, rebuild]);

    const handleMutation = useCallback(() => {
      const root = rootRef.current;
      if (!root) return;
      const active = document.activeElement === root;
      const selection = active ? getSelectionLineCol(root) : null;
      const next = serializeEditable(root);
      const lines = tokenizeMarkdownSource(next);
      if (next === "") {
        if (root.childNodes.length > 0) {
          root.replaceChildren();
          if (active) restoreSelection(root, { start: { line: 0, column: 0 }, end: { line: 0, column: 0 } });
        }
      } else if (!stylesMatch(root, lines)) {
        renderInto(root, lines);
        if (active && selection) restoreSelection(root, selection);
      }
      if (next !== lastValueRef.current) {
        lastValueRef.current = next;
        onChange(next);
      }
    }, [onChange]);

    useImperativeHandle(
      ref,
      () => ({
        insertText(text: string) {
          const root = rootRef.current;
          if (!root) return;
          if (!root.contains(document.activeElement)) {
            root.focus();
            const children = Array.from(root.childNodes);
            if (children.length === 0) {
              restoreSelection(root, { start: { line: 0, column: 0 }, end: { line: 0, column: 0 } });
            } else {
              const line = children.length - 1;
              const column = lineContentLength(children[line]);
              restoreSelection(root, { start: { line, column }, end: { line, column } });
            }
          }
          if (insertTextAtSelection(root, text)) handleMutation();
        },
        focusEnd() {
          const root = rootRef.current;
          if (!root) return;
          root.focus();
          const children = Array.from(root.childNodes);
          if (children.length === 0) {
            restoreSelection(root, { start: { line: 0, column: 0 }, end: { line: 0, column: 0 } });
          } else {
            const line = children.length - 1;
            const column = lineContentLength(children[line]);
            restoreSelection(root, { start: { line, column }, end: { line, column } });
          }
          root.scrollTop = root.scrollHeight;
        },
      }),
      [handleMutation],
    );

    const applyEnter = useCallback(() => {
      const root = rootRef.current;
      if (root && insertTextAtSelection(root, "\n")) handleMutation();
    }, [handleMutation]);

    useEffect(() => {
      const root = rootRef.current;
      if (!root) return;
      const onBeforeInput = (event: Event) => {
        const input = event as InputEvent;
        if (composingRef.current || input.isComposing) return;
        if (input.inputType === "insertParagraph" || input.inputType === "insertLineBreak") {
          event.preventDefault();
          applyEnter();
        }
      };
      root.addEventListener("beforeinput", onBeforeInput);
      return () => root.removeEventListener("beforeinput", onBeforeInput);
    }, [applyEnter]);

    const onKeyDown = (event: KeyboardEvent<HTMLDivElement>) => {
      if (event.nativeEvent.isComposing || composingRef.current) return;
      if (event.key === "Enter" && !event.metaKey && !event.ctrlKey && !event.altKey) {
        event.preventDefault();
        applyEnter();
      }
    };

    const onPaste = (event: ClipboardEvent<HTMLDivElement>) => {
      event.preventDefault();
      const files = event.clipboardData?.files;
      if (files && files.length > 0 && onImageFile) {
        const imageFile = Array.from(files).find((file) => file.type.startsWith("image/"));
        if (imageFile) {
          onImageFile(imageFile);
          return;
        }
      }
      const text = event.clipboardData?.getData("text/plain") ?? "";
      if (!text) return;
      const root = rootRef.current;
      if (root && insertTextAtSelection(root, text)) handleMutation();
    };

    const onDrop = (event: DragEvent<HTMLDivElement>) => {
      event.preventDefault();
      const files = event.dataTransfer?.files;
      if (!files || files.length === 0) return;
      const imageFile = Array.from(files).find((file) => file.type.startsWith("image/"));
      if (imageFile && onImageFile) onImageFile(imageFile);
    };

    return (
      <div
        id={id}
        ref={rootRef}
        className="editor-body markdown-source-editor"
        contentEditable
        role="textbox"
        aria-multiline="true"
        aria-label={ariaLabel}
        data-placeholder={placeholder ?? ""}
        spellCheck
        suppressContentEditableWarning
        onInput={() => {
          if (composingRef.current) return;
          handleMutation();
        }}
        onKeyDown={onKeyDown}
        onPaste={onPaste}
        onDragOver={(event) => event.preventDefault()}
        onDrop={onDrop}
        onCompositionStart={() => {
          composingRef.current = true;
        }}
        onCompositionEnd={() => {
          composingRef.current = false;
          handleMutation();
        }}
      />
    );
  },
);
