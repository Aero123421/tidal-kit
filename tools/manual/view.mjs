import { Attr } from "../../bindings/js/index.js";
import { paper, ink, muted, accent } from "./article.mjs";

const rail = 0xebece6, dark = 0x172e35, pale = 0xcae7e1, rule = 0xc7d0cc;
const chosen = 0x0b525a, gold = 0xffd285;

export function geometry(ui, editing) {
  const w = ui.width, h = ui.height;
  if (w < 28 || h < 7) return null;
  const area = { x: 0, y: 1, width: w, height: h - 2 };
  const columns = ui.arrange(area, "columns", 0, [
    { min: 26, max: 40, priority: 1, weight: 1 }, { min: 46, weight: 3 },
  ]);
  const both = columns.shown === 2;
  const sidebar = both ? columns.rects[0] : editing ? area : null;
  const page = both ? columns.rects[1] : editing ? null : area;
  const width = page ? Math.min(page.width - 4, 94) : 0;
  const body = page && { x: page.x + ((page.width - width) >> 1), y: 3, width, height: h - 4 };
  const stride = h >= 19 ? 3 : h >= 13 ? 2 : 1;
  return { w, h, sidebar, body, stride, rows: Math.floor((h - 2) / stride) };
}

function pathLabel(entry) {
  return entry.file.replace(/^docs\//, "").replace(/^bindings\//, "").replace(/\/README(?=\.)/, "")
    .replace(/(?:\.ja|\.en)?\.md$/, "") + ":" + entry.line;
}

function indexColumn(ui, box, stride, list, results) {
  const width = box.width;
  ui.fill(0, 1, width, box.height, " ", { bg: rail });
  if (!results.length) ui.text(1, 2, "No results", { fg: ink, bg: rail, attrs: Attr.bold });
  for (let i = list.first; i < Math.min(list.count, list.first + list.rows); i++) {
    const y = 1 + (i - list.first) * stride;
    const entry = results[i], active = i === list.selected;
    const bg = active ? chosen : rail;
    if (active) {
      ui.fill(0, y, width, stride, " ", { bg });
      ui.text(0, y, "›", { fg: gold, bg, attrs: Attr.bold });
    }
    if (stride > 1) {
      const fg = active ? pale : muted;
      ui.text(2, y, pathLabel(entry), { fg, bg, maxWidth: width - 7 });
      ui.text(width - 4, y, entry.lang.toUpperCase(), { fg, bg });
    }
    const height = Math.max(1, stride - 1);
    const clip = ui.wrappedHeight(entry.title, width - 3, { maxRows: height + 1, wrap: "prose" }) > height;
    const top = stride > 1 ? y + 1 : y;
    const fg = active ? paper : ink;
    ui.wrappedText(entry.title, { x: 2, y: top, width: width - (clip ? 4 : 3), height, fg, bg,
      attrs: active ? Attr.bold : 0, wrap: "prose" });
    if (clip) ui.text(width - 2, top + height - 1, "…", { fg, bg });
  }
}

const browse = [
  { key: "/", label: "Search", compact: "", priority: 10 },
  { key: "↑↓", label: "Section", compact: "", priority: 9 },
  { key: "PgUp/Dn", label: "Read", compact: "", priority: 8 },
  { key: "n", label: "Match", priority: 3 },
  { key: "Tab", label: "Link", priority: 4 },
  { key: "←", label: "Back", priority: 5 },
  { key: "p", label: "Print", priority: 6 },
  { key: "q", label: "Quit", compact: "", priority: 10 },
];
const search = [
  { key: "↑↓", label: "Section", compact: "" },
  { key: "Enter", label: "Read", priority: 10 },
  { key: "Esc", label: "Cancel", priority: 10, compact: "" },
];

export function paint(ui, boxes, state) {
  ui.clear(paper);
  if (!boxes) {
    if (ui.width >= 6) ui.text(0, 0, "28 x 7", { bg: paper, fg: ink });
    return;
  }
  const { w, h, sidebar, body, stride } = boxes;
  const { results, entry, field, editing, list, page, first, link, match, back } = state;
  const count = (entry ? list.selected + 1 : 0) + " / " + results.length;
  ui.fill(0, 0, w, 1, " ", { bg: dark });
  const left = w >= 50 ? 14 : 3;
  if (w >= 50) ui.text(1, 0, "Tidal Kit", { bg: dark, fg: paper, attrs: Attr.bold });
  ui.text(left - 2, 0, "/", { bg: dark, fg: gold, attrs: Attr.bold });
  const available = w - count.length - left - 2;
  if (editing) field.draw(ui, { x: left, y: 0, height: 1, width: available,
    theme: { bg: dark, fg: paper, muted: pale, accent: gold } });
  else ui.text(left, 0, field.value || "Search the manual", { bg: dark, fg: field.value ? paper : pale,
    maxWidth: available });
  ui.text(w - count.length - 1, 0, count, { bg: dark, fg: pale });
  if (sidebar) indexColumn(ui, sidebar, stride, list, results);
  if (body && !page) {
    ui.text(body.x, 2, "No results", { fg: ink, bg: paper, attrs: Attr.bold });
    ui.text(body.x, 3, "/ to edit the search", { fg: muted, bg: paper });
  }
  if (body && page) {
    const { doc } = page;
    const bar = doc.rows > body.height;
    const progress = bar ? (first + 1) + "–" + Math.min(first + body.height, doc.rows) + " / " + doc.rows : "";
    const width = body.width - (body.width > 40 ? progress.length + 1 : 0);
    const source = entry.file + ":" + entry.line;
    ui.text(body.x, 1, source.length > width ? "…" + source.slice(1 - width) : source,
      { fg: accent, bg: paper, maxWidth: width });
    if (body.width > 40) ui.text(body.x + body.width - progress.length, 1, progress, { fg: muted, bg: paper });
    const current = page.links[link] ?? page.hits[match];
    const highlight = current && { ...current, fg: link >= 0 ? paper : ink, bg: link >= 0 ? chosen : gold,
      attrs: link >= 0 ? Attr.underline : Attr.bold };
    page.paint(body, first, highlight);
    if (bar) {
      const grip = Math.max(1, Math.floor(body.height * body.height / doc.rows));
      const y = Math.round(first * (body.height - grip) / (doc.rows - body.height));
      ui.fill(w - 1, body.y, 1, body.height, "│", { fg: rule, bg: paper });
      ui.fill(w - 1, body.y + y, 1, grip, "┃", { fg: accent, bg: paper });
    }
  }
  const options = { y: h - 1, gap: 2, align: "center",
    key: { fg: paper, bg: dark, attrs: Attr.bold }, label: { fg: pale, bg: dark } };
  if (!field.canSubmit) {
    ui.fill(0, h - 1, w, 1, " ", { bg: dark });
    ui.text(1, h - 1, "Rejected · Esc to cancel", { bg: dark, fg: gold, attrs: Attr.bold });
  } else if (link >= 0 && page && !editing) {
    ui.fill(0, h - 1, w, 1, " ", { bg: dark });
    ui.text(1, h - 1, "Enter → " + page.links[link].target.title, { bg: dark, fg: gold, maxWidth: w - 2 });
  } else {
    const items = editing ? search : browse.filter(hint =>
      (hint.key !== "Tab" || page?.links.length) && (hint.key !== "n" || page?.hits.length > 1) &&
      (hint.key !== "←" || back.length) && (hint.key !== "p" || entry));
    ui.hints(items, options);
  }
}
