import { Attr } from "../../bindings/js/index.js";
import { formatLine } from "../../bindings/js/markdown.js";

export const paper = 0xf9f8f3, ink = 0x19252d, muted = 0x4c5a64, accent = 0x005f67;
const codePaper = 0xe5eaed;
const styles = {
  code: { fg: 0x783455, bg: codePaper },
  strong: { fg: ink, attrs: Attr.bold },
  emphasis: { fg: ink, attrs: Attr.italic },
  heading: { fg: ink, attrs: Attr.bold },
  link: { fg: accent, attrs: Attr.underline },
  quote: { fg: muted, attrs: Attr.italic },
  table: { fg: 0x704622, attrs: Attr.bold },
};

// Markdown delimiters are useful in the exported source, but they get in
// the way of reading and hit testing. Map the displayed UTF-8 bytes instead.
export function article(ui, manual, entry, width) {
  let text = "", bytes = 0, state, block, table = false;
  const links = [], spans = [], blocks = [];
  function append(value, style, target) {
    if (!value) return;
    const start = bytes;
    bytes += Buffer.byteLength(value);
    text += value;
    if (style) {
      const span = { start, end: bytes, bg: paper, ...style };
      if (target) span.tag = links.push({ start, end: bytes, target });
      spans.push(span);
    }
  }
  for (const line of entry.text.trimEnd().split("\n")) {
    const parsed = formatLine(line, state);
    state = parsed.state;
    if (parsed.spans[0]?.kind === "fence") {
      if (state.fence) {
        block = { start: bytes };
        blocks.push(block);
      } else {
        block.end = bytes;
        block = undefined;
      }
      continue;
    }
    if (block) {
      append(line, { fg: 0x173b58, bg: codePaper });
      append("\n");
      continue;
    }
    if (/^\s*<\/?(?:picture|source|img)\b/.test(line)) continue;
    const row = /^\s*\|.*\|\s*$/.test(line);
    if (row && /^\s*\|[- :|]+\|\s*$/.test(line)) continue;
    for (const { text: token, kind } of parsed.spans) {
      if (kind === "link") {
        const at = token.indexOf("](");
        const label = token.slice(1, at).replaceAll("`", "");
        const target = manual.resolve(entry, token.slice(at + 2, -1));
        append(label, target ? styles.link : styles.strong, target);
      } else if (kind === "code") {
        append(token.replace(/^`+|`+$/g, ""), styles.code);
      } else if (kind === "strong" || kind === "emphasis") {
        const n = kind === "strong" ? 2 : 1;
        append(token.slice(n, -n), styles[kind]);
      } else {
        let value = kind === "heading" ? token.replace(/^#{1,6}\s+/, "") : token;
        if (row) value = value.replace(/^\| | \|$/g, "").replaceAll(" | ", "  ·  ");
        append(value, row && !table ? styles.table : styles[kind]);
      }
    }
    table = row;
    append("\n");
  }
  if (block) block.end = bytes;
  const doc = ui.document(text.slice(0, -1), width, { wrap: "prose" });
  doc.setSpans(spans);
  function paint(bounds, first, highlight) {
    // Paint the margins and any empty lines inside a code block too.
    const top = doc.row(first)?.start ?? 0;
    for (const { start, end } of blocks) {
      if (end <= top || start >= doc.byteLength || end === start) continue;
      const y = Math.max(0, doc.locate(start).row - first);
      if (y >= bounds.height) break;
      const last = doc.locate(end - 1).row - first;
      ui.fill(bounds.x - 1, bounds.y + y, bounds.width + 2,
        Math.max(0, Math.min(bounds.height, last + 1) - y), " ", { bg: codePaper });
    }
    doc.draw(ui, { ...bounds, first, fg: ink, bg: paper, highlight });
  }
  return { doc, links, paint };
}
