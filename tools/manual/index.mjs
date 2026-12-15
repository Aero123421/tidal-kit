import { lstatSync, readFileSync, readdirSync } from "node:fs";
import { join, posix } from "node:path";
import { fileURLToPath } from "node:url";
import { stripVTControlCharacters } from "node:util";

const root = fileURLToPath(new URL("../../", import.meta.url));
const bindings = ["rust", "go", "js", "python", "react", "solid", "zig17"];

// The SDK can contain vendor trees, build caches and links outside the checkout.
// List only the guide directories and check every component before descending.
export function loadManual() {
  const files = new Map();
  function read(directory, pattern) {
    let base = root;
    for (const part of directory.split("/")) {
      base = join(base, part);
      if (!lstatSync(base, { throwIfNoEntry: false })?.isDirectory()) return;
    }
    for (const file of readdirSync(base, { withFileTypes: true })) {
      if (file.isFile() && pattern.test(file.name))
        files.set(posix.join(directory, file.name), readFileSync(join(base, file.name), "utf8"));
    }
  }
  read(".", /\.md$/i);
  read("docs", /\.md$/i);
  for (const dir of [...bindings.map(name => "bindings/" + name), "starter", "playground"])
    read(dir, /^README.*\.md$/i);
  read("skills/tidal-kit", /^SKILL\.md$/);
  return indexManual(files);
}

const first = ["docs/README.md", "docs/STARTERS.md", "docs/STARTERS.ja.md", "README.md", "README.ja.md",
  "docs/CHOOSE.md", "docs/CHOOSE.ja.md", "docs/DOCTOR.md", "docs/DOCTOR.ja.md"];
const priority = new Map(first.map((file, index) => [file, index]));
const fold = text => text.normalize("NFKC").toLowerCase();
const japanese = /[\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Han}]/u;
const fragmentKey = text => fold(decodeURIComponent(text)).replaceAll(" ", "-");
const slug = title => fold(title).replace(/[^\p{L}\p{M}\p{N} _-]/gu, "").replaceAll(" ", "-");

function printable(raw) {
  if (/[\x1b\x9b]/.test(raw)) raw = stripVTControlCharacters(raw);
  return raw.replace(/[\x00-\x08\x0b-\x1f\x7f-\x9f]/g, "");
}

function heading(raw) {
  return printable(raw).replace(/[ \t]+#+[ \t]*$/, "").trim()
    .replace(/!?\[([^\]]+)\]\([^)]*\)/g, "$1")
    .replace(/`+([^`]+)`+|\*{1,2}([^*]+)\*{1,2}/g, "$1$2")
    .replace(/\s+/g, " ");
}

// Store command words only. The reader never interprets shell syntax.
function command(part, line) {
  const words = fold(line).trim().replace(/^\$\s+/, "").split(/\s+/);
  if (words.length > 1 && /^[a-z0-9_./-]+$/.test(words[0])) part.commands.push(words);
}

function section(start, title) {
  return { start, title, samples: [], commands: [], tableHosts: new Set() };
}

// Split on ATX headings. A shorter fence, another delimiter or an info
// string inside an example cannot end it. Retain the original line numbers.
function sections(file, source) {
  const lines = source.replace(/^\uFEFF/, "").split(/\r\n?|\n/);
  const parts = [];
  let fence, language, start;
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i];
    const marker = /^ {0,3}(`{3,}|~{3,})(.*)$/.exec(line);
    if (fence) {
      if (marker && marker[1].startsWith(fence) && !marker[2].trim()) {
        if (language === "shell" && parts.length) {
          for (let j = start; j < i; j++) command(parts.at(-1), lines[j]);
        } else if (language && parts.length) {
          // Keep exact API spellings and their words (PickCLI also matches pick).
          const code = lines.slice(start, i).join("\n");
          const words = code.replace(/([a-z])([A-Z])/g, "$1 $2");
          const text = fold(code === words ? code : code + "\n" + words);
          parts.at(-1).samples.push({ language, text });
        }
        fence = undefined;
      }
      continue;
    }
    if (marker && (marker[1][0] !== "`" || !marker[2].includes("`"))) {
      fence = marker[1];
      const tag = fold(marker[2].trim().split(/\s+/, 1)[0]);
      language = ["sh", "shell", "bash", "console"].includes(tag) ? "shell" : hosts.get(tag);
      start = i + 1;
      continue;
    }
    const match = /^ {0,3}#{1,6}[ \t]+(.+)$/.exec(line);
    if (match) parts.push(section(i, heading(match[1])));
    if (parts.length && line.includes("`")) {
      const part = parts.at(-1);
      // Inline terms like `python pick_many` can be search examples.
      // Require a path, option or command table before treating prose as shell.
      for (const [, code] of line.matchAll(/`([^`]+)`/g)) {
        if (/\/|\s-/.test(code) || /^ *\|/.test(line)) command(part, code);
      }
      const column = /^ *\|([^|]+)\|/.exec(line);
      if (column) for (const host of hints(fold(column[1]))) part.tableHosts.add(host);
    }
  }
  if (!parts.length && source.trim()) parts.push(section(0, posix.basename(file, ".md")));
  const book = parts[0]?.title;
  return parts.map(({ start, title, samples, commands, tableHosts }, i) => {
    const text = printable(lines.slice(start, parts[i + 1]?.start).join("\n").trimEnd());
    // Some Japanese guides use an English product name as the book title.
    const ja = japanese.test(book) || japanese.test(title) || /[ぁ-ゖ]{2,}/.test(text.slice(0, 512));
    const lang = /\.ja\.md$/i.test(file) || (!/\.en\.md$/i.test(file) && ja) ? "ja" : "en";
    return { entry: { file, line: start + 1, title, book, text, lang }, samples, commands, tableHosts };
  });
}

// Language names are whole words. In particular, "go" in "ongoing" and
// "ts" in "widgets" are not evidence of examples for those bindings.
const hosts = new Map();
for (const names of [
  ["js", "ts", "javascript", "typescript", "js/ts", "node", "node.js", "nodejs", "jsx", "tsx", "mjs", "mts"],
  ["python", "py", "python3"], ["go", "golang"], ["rust", "rs"], ["zig"], ["zig17"],
  ["c", "c11"], ["react"], ["solid"],
]) for (const name of names) hosts.set(name, names[0]);

const aliases = [...hosts.keys()].filter(name => /^\w+$/.test(name));
const languageWord = new RegExp("\\b(?:" + aliases.join("|") + ")\\b", "g");
const noHints = new Set();
function hints(text) {
  const matches = text.match(languageWord);
  return matches ? new Set(matches.map(name => hosts.get(name))) : noHints;
}

// Prefer the word "arc" over "search" or "archive", retaining partial API
// matches below. Japanese terms need no spaces. Treat "_" as a separator.
function wordOffset(text, term) {
  let i = text.indexOf(term);
  if (i < 0 || term.length < 3) return i;
  const left = /^[a-z0-9]/.test(term), right = /[a-z0-9]$/.test(term);
  for (; i >= 0; i = text.indexOf(term, i + 1)) {
    if (left && i && /[a-z0-9]/.test(text[i - 1])) continue;
    if (right && i + term.length < text.length && /[a-z0-9]/.test(text[i + term.length])) continue;
    return i;
  }
  return -1;
}

function score(row, term, topics) {
  if (term === "ja" || term === "en") return row.entry.lang === term ? 1 : 0;
  const host = hosts.get(term);
  if (host) {
    // Zig's source SDK and the native adapter both have "Zig" in their
    // titles. Keep the adapter searchable but prefer source examples by default.
    if (host === "zig") {
      if (row.file === "starter/readme.md") return 225 + (row.intro ? 4 : 0);
      if (row.guides.has("zig17") && !topics.some(t => /^0\.\d/.test(t) && row.book.includes(t))) return 18;
    }
    const guide = row.guides.has(host);
    if (!topics.length) {
      // A host alone asks for its entry guide, even if another book names it.
      if (row.intro && (hosts.get(row.stem) === host || row.file.startsWith("bindings/" + host + "/")))
        return 218;
      if (guide) return 210 + (row.intro ? 4 : 0);
    } else {
      // Prefer an example using the topic over a list of links. Require all
      // terms in one fence so a different language's example can't qualify.
      if (row.samples.some(s => s.language === host && topics.every(t => wordOffset(s.text, t) >= 0)))
        return guide ? 220 : 205;
      if (guide) return 175;
    }
    if (row.titles.has(host)) return 105;
    if (row.languages.has(host)) return 18;
    return 0;
  }
  if (row.title === term) return 180;
  if (row.stem === term && row.intro) return 150;
  const titleAt = wordOffset(row.title, term);
  if (titleAt >= 0) return titleAt === 0 ? 125 : 110;
  if (row.stem === term) return 75;
  if (wordOffset(row.book, term) >= 0) return 55;
  if (wordOffset(row.file, term) >= 0) return 40;
  const offset = wordOffset(row.body, term);
  if (offset >= 0)
    return 25 + (offset < 300 ? 5 : 0) + (row.body.includes(term, offset + term.length) ? 8 : 0);
  if (row.title.includes(term)) return 12;
  return row.file.includes(term) || row.book.includes(term) || row.body.includes(term) ? 3 : 0;
}

// Prefer words from a single command to incidental matches throughout a
// section. Allow omitted operands (for example, a local project name).
function commandMatch(words, terms) {
  if (words[0] !== terms[0] && words[0] !== "./" + terms[0]) return false;
  let i = 1;
  for (let j = 1; j < terms.length; j++) {
    const at = words.indexOf(terms[j], i);
    if (at < 0) return false;
    i = at + 1;
  }
  return true;
}

export function indexManual(files) {
  const rows = [], books = new Map();
  const ordered = [...files.keys()].sort();
  ordered.sort((a, b) => (priority.get(a) ?? first.length) - (priority.get(b) ?? first.length));
  for (const file of ordered) {
    const anchors = new Map();
    const blocks = sections(file, files.get(file));
    const parts = blocks.map(block => block.entry);
    if (!parts.length) continue;
    const path = fold(file), book = fold(parts[0].book);
    const stem = posix.basename(path).replace(/(?:\.(?:ja|en))?\.md$/, "");
    const guides = hints(path + " " + book);
    books.set(file, { first: parts[0], anchors, parts });
    for (const { entry, samples, commands, tableHosts } of blocks) {
      const base = slug(entry.title);
      let anchor = base;
      for (let i = 1; anchors.has(anchor); i++) anchor = base + "-" + i;
      const title = fold(entry.title), body = fold(entry.text);
      rows.push({ entry, samples, commands, tableHosts, intro: entry === parts[0], title, body, file: path, book, stem,
        guides, titles: hints(title), languages: hints(body) });
      anchors.set(anchor, entry);
    }
  }
  const entries = rows.map(row => row.entry);
  const known = new Set(entries);

  // Undefined leaves an ordinary word query alone. A missing destination
  // returns null so even a literal mention elsewhere cannot become a hit.
  function locate(query) {
    const match = /^(.+\.md)([:#])(\S*)$/i.exec(query.trim());
    if (!match) return;
    const [, path, separator, target] = match;
    const book = books.get(path);
    if (!book && /\s/.test(path)) return;
    if (!target || /[\x00-\x1f\x7f-\x9f]/.test(query)) return null;
    if (separator === ":")
      return book?.parts.find(entry => String(entry.line) === target) ?? null;
    try {
      const guide = book ?? books.get(decodeURIComponent(path));
      return guide?.anchors.get(fragmentKey(target)) ?? null;
    } catch { return null; }
  }

  function search(query) {
    const exact = locate(query);
    if (exact !== undefined) return exact ? [exact] : [];
    const terms = [...new Set(fold(query).split(/\s+/).filter(Boolean))];
    if (!terms.length) return entries.slice();
    const results = [];
    const words = terms.filter(t => t !== "ja" && t !== "en");
    const topics = words.filter(t => !hosts.has(t));
    const commandQuery = topics.length && (words.length > 1 || words[0].startsWith("./"));
    const stem = topics.join("-");
    const requested = words.filter(t => hosts.has(t)).map(t => hosts.get(t));
    const lang = japanese.test(query) ? "ja" : "en";
    outer: for (const row of rows) {
      let total = row.entry.lang === lang ? 1 : 0;
      for (const term of terms) {
        const points = score(row, term, topics);
        if (!points) continue outer;
        total += points;
      }
      let rank = 0;
      // When translations show the same command, prefer the query language
      // before incidental differences in prose length or term frequency.
      if (commandQuery && row.commands.some(line => commandMatch(line, words)))
        rank = row.entry.lang === lang ? 4 : 3;
      else if (row.stem === stem) {
        // A named guide can show an API without repeating the guide's
        // name in the sample. Prefer runnable code, then a host's table row.
        if (!requested.length) rank = row.intro ? 1 : 0;
        else if (requested.every(host => row.samples.some(s => s.language === host))) rank = 2;
        else if (requested.every(host => row.tableHosts.has(host))) rank = 1;
      }
      results.push({ entry: row.entry, rank, total });
    }
    results.sort((a, b) => b.rank - a.rank || b.total - a.total);
    return results.map(hit => hit.entry);
  }

  // Lookups never open files. Even a decoded link must name a document
  // already in this catalog, and a missing fragment is a broken link.
  function resolve(from, href) {
    if (!known.has(from) || typeof href !== "string" || !href.trim()) return null;
    const [path, ...fragment] = href.trim().split("#");
    let relative, anchor;
    try {
      relative = decodeURIComponent(path.split("?", 1)[0]);
      anchor = fragmentKey(fragment.join("#"));
    } catch { return null; }
    if (/^(?:\/|[a-z][a-z\d+.-]*:)|[\\\x00-\x1f]/i.test(relative)) return null;
    const file = relative ? posix.join(posix.dirname(from.file), relative) : from.file;
    const book = books.get(file) ?? books.get(posix.join(file, "README.md"));
    if (!book) return null;
    return anchor ? book.anchors.get(anchor) ?? null : book.first;
  }

  return { entries, search, resolve, locate };
}
