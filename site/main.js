import { workbench } from "./workbench.js";
import { coast, progress, panels, columns } from "./examples.js";

const $ = (id) => document.getElementById(id);
const repo = "https://github.com/Aero123421/tidal-kit";
const manual = document.documentElement.hasAttribute("data-manual");
const file = (path) =>
  manual
    ? "./guide/?lang=" + local("en", "ja") + "#/" + path
    : repo + "/blob/main/" + path;
const languages = [
  ["Zig", "zig desk --template projects", "Zig 0.14.1", "docs/EMBED.md"],
  [
    "Rust",
    "rust inbox --template jobs",
    "Rust 1.74+",
    "bindings/rust/README.md",
  ],
  [
    "Go",
    "go draft --template compose",
    "Go 1.20+ · cgo",
    "bindings/go/README.md",
  ],
  ["C", "c print-jobs --template queue", "C11", "docs/C.md"],
  [
    "Python",
    "python notes --template snippets",
    "Python 3.9+",
    "bindings/python/README.md",
  ],
  [
    "JavaScript",
    "js viewer --template dashboard",
    "Node.js 20+ · npm",
    "bindings/js/README.md",
  ],
  [
    "TypeScript",
    "ts colors --template palette",
    "Node.js 22.18+ · npm",
    "bindings/js/README.md",
  ],
];
// Receiver, draw call, application entry, off-screen surface, test harness.
const api = [
  [
    "ui.Canvas",
    '_ = canvas.text(2, 1, "Tidal", .{ .fg = 0x84e1c2, .bg = 0x102831 });',
    "ui.run",
    "ui.Grid",
    "ui.testing.init",
  ],
  [
    "Tidal",
    'let cells = ui.text(2, 1, "Tidal", Style::default())?;',
    "run",
    "Tidal",
    "TestScreen",
  ],
  [
    "*tidal.Surface",
    'cells, err := ui.Text(2, 1, "Tidal", tidal.Style{FG: 0x84e1c2, BG: 0x102831})',
    "Run",
    "Surface",
    "NewTestScreen",
  ],
  [
    "tidal_ctx *",
    'uint32_t cells = tidal_text(ui, 2, 1, 5, "Tidal", 5, 0x84e1c2, 0x102831, 0);',
    "tidal_run",
    "tidal_create",
    "tidal_test_screen",
  ],
  ["Tidal", 'cells = ui.text(2, 1, "Tidal")', "App.run", "Tidal", "TestScreen"],
  [
    "Tidal",
    'const cells = ui.text(2, 1, "Tidal");',
    "runApp",
    "Tidal",
    "TestScreen",
  ],
  [
    "Tidal",
    'const cells: number = ui.text(2, 1, "Tidal");',
    "runApp",
    "Tidal",
    "TestScreen",
  ],
];
const samples = [
  [coast, "Cells", "セル描画", "Hour", "時刻", 6, 18, 13, ":00"],
  [progress, "Progress", "進捗", "Transfer", "転送", 0, 100, 54, "%"],
  [panels, "Panels", "パネル", "Left pane", "左幅", 13, 35, 21, " col"],
  [columns, "Unicode", "文字幅", "Limit", "上限", 2, 24, 9, " col"],
];
const resources = [
  ["Build a starter app", "サンプルから始める", "STARTERS"],
  ["Design for narrow terminals", "狭い画面の設計", "DESIGN"],
  ["Draw on a canvas", "キャンバスに描画", "CANVAS"],
  ["Handle keyboard shortcuts", "ショートカットの実装", "SHORTCUTS"],
  ["Ship a standalone app", "アプリの配布", "DISTRIBUTION"],
  ["Compare language APIs", "言語別 API 一覧", "API"],
];
const url = new URL(location.href);
let ja = url.searchParams.get("lang") === "ja";
let updateWorkbench;
let sample = 0,
  language = 0,
  ui,
  failed = false;
const local = (en, jp) => (ja ? jp : en);
const doc = (name) =>
  file(
    "docs/" +
      name +
      (name === "API" ? local(".en", "") : local("", ".ja")) +
      ".md",
  );
const range = $("value");

function choices(id, items, select) {
  items.forEach((_, i) => {
    const button = document.createElement("button");
    button.onclick = () => select(i);
    $(id).append(button);
  });
}
function buttons(id, current, labels) {
  [...$(id).children].forEach((button, i) => {
    button.textContent = labels[i];
    button.setAttribute("aria-pressed", String(i === current));
  });
}
function project(i) {
  language = i;
  buttons(
    "languages",
    i,
    languages.map((row) => row[0]),
  );
  const [, args, tools, path] = languages[i];
  const [key, name, , template] = args.split(" ");
  const sdk = !$("sdkHelp").hidden;
  const tag = $("release").textContent;
  $("archive").textContent = "TidalKit-" + tag.slice(1) + ".zip";
  $("archive").href =
    repo + "/releases/download/" + tag + "/" + $("archive").textContent;
  const build = sdk
    ? ""
    : ["rust", "c", "go"].includes(key)
      ? "native-static"
      : key === "python"
        ? "native pixels"
        : "";
  const prefix = build ? " --prefix zig-out" : "";
  const [receiver, snippet, ...methods] = api[i];
  $("receiver").textContent = receiver;
  $("call").textContent = snippet;
  $("lookup").replaceChildren(
    ...[
      local("Run an app", "アプリを起動"),
      local("Draw in memory", "メモリ上に描画"),
      local("Test a frame", "画面をテスト"),
    ].flatMap((name, j) => {
      const dt = document.createElement("dt");
      dt.textContent = name;
      const dd = document.createElement("dd");
      dd.textContent = methods[j];
      return [dt, dd];
    }),
  );
  $("tools").textContent = (build ? "Zig 0.14.1 · " : "") + tools;
  $("tools").href =
    ja && ["c", "js", "ts"].includes(key)
      ? file(path.replace(".md", ".ja.md"))
      : file(path);
  $("commands").textContent = [
    ...(sdk
      ? ["python3 tidal --version"]
      : ["git clone --branch " + tag + " " + repo + ".git", "cd tidal-kit"]),
    ...(build ? ["zig build " + build + " -Doptimize=ReleaseSafe"] : []),
    "python3 tidal doctor " + key + " --template " + template + prefix,
    "python3 tidal new " + args + prefix,
    "python3 tidal test " + name,
    "python3 tidal run " + name + (key === "js" ? " -- README.md" : ""),
  ].join("\n");
}
function render() {
  const [draw, en, jp, label, localized, , , , unit] = samples[sample];
  document.querySelector("label[for=value]").textContent = local(
    label,
    localized,
  );
  $("custom").hidden = draw !== columns;
  const labelText = $("testLabel").value.replace(
    /[\u0000-\u001f\u007f-\u009f]/g,
    "",
  );
  const value = Number(range.value);
  const params = draw === columns ? [value, labelText] : [value];
  const output = value + unit;
  document.querySelector("output").value = output;
  range.setAttribute("aria-valuetext", output);
  $("example").textContent = [
    'import { Tidal } from "./bindings/js/index.js";',
    "",
    draw.toString(),
    "",
    "const ui = await Tidal.create(60, 16);",
    draw.name +
      "(ui, " +
      params.map((x) => JSON.stringify(x)).join(", ") +
      ");",
    "console.log(ui.snapshotSvg());",
    "ui.destroy();",
  ].join("\n");
  if (!ui) return;
  draw(ui, ...params);
  const src =
    "data:image/svg+xml;charset=utf-8," + encodeURIComponent(ui.snapshotSvg());
  $("screen").src = $("save").href = src;
  $("screen").alt =
    local(en, jp) +
    " · " +
    output +
    (sample
      ? "\n" + ui.snapshot()
      : local(" · Pacific coast", " · 太平洋の海岸"));
}
function select(i) {
  sample = i;
  range.min = samples[i][5];
  range.max = samples[i][6];
  range.value = samples[i][7];
  buttons(
    "catalog",
    sample,
    samples.map((s) => local(s[1], s[2])),
  );
  render();
}
function codeLabel() {
  $("code").textContent = $("source").hidden
    ? local("View code", "コードを見る")
    : local("Hide code", "閉じる");
}
function translate() {
  document.documentElement.lang = local("en", "ja");
  document.title =
    "Tidal Kit — " +
    local("Terminal UI framework", "ターミナル UI フレームワーク");
  $("locale").textContent = local("日本語", "English");
  $("locale").lang = local("ja", "en");
  document.querySelectorAll("[data-ja]").forEach((el) => {
    el.dataset.en ??= el.innerHTML;
    el.innerHTML = local(el.dataset.en, el.dataset.ja);
  });
  if (manual) {
    $("examples").textContent = local("Gallery", "作例ギャラリー");
    $("examples").href = file("gallery");
    document.querySelector(".brand").href = "?lang=" + local("en", "ja");
    $("manual").href = doc("INSTALL");
  }
  $("api").href = doc("API");
  $("guide").href = doc("PROJECT-CLI");
  $("resources").replaceChildren(
    ...resources.map(([en, jp, path]) => {
      const a = document.createElement("a");
      a.href = doc(path);
      a.textContent = local(en, jp);
      return a;
    }),
  );
  buttons(
    "catalog",
    sample,
    samples.map((s) => local(s[1], s[2])),
  );
  project(language);
  updateWorkbench?.();
  codeLabel();
  if (failed)
    $("status").textContent = local("Wasm unavailable", "Wasm 読込失敗");
  render();
}

$("locale").onclick = () => {
  ja = !ja;
  const next = new URL(location.href);
  next.searchParams.set("lang", local("en", "ja"));
  if (/^https?:$/.test(location.protocol)) history.replaceState(null, "", next);
  translate();
};
$("code").onclick = () => {
  $("source").hidden = !$("source").hidden;
  $("code").setAttribute("aria-expanded", String(!$("source").hidden));
  codeLabel();
  if (!$("source").hidden) $("source").scrollIntoView({ block: "nearest" });
};
for (const button of document.querySelectorAll("[data-copy]")) {
  let timer;
  button.onclick = async () => {
    const pre = $(button.dataset.copy);
    try {
      await navigator.clipboard.writeText(pre.textContent);
      button.textContent = local("Copied", "コピー済み");
    } catch {
      window.getSelection().selectAllChildren(pre);
      button.textContent = local("Copy selection", "選択範囲をコピー");
    }
    clearTimeout(timer);
    timer = setTimeout(
      () => (button.textContent = local("Copy", "コピー")),
      1800,
    );
  };
}
for (const [i, button] of [...$("origin").children].entries()) {
  button.onclick = () => {
    $("sdkHelp").hidden = i !== 0;
    $("sourceHelp").hidden = i === 0;
    for (const mode of $("origin").children)
      mode.setAttribute("aria-pressed", String(mode === button));
    project(language);
  };
}
$("examples").onclick = () => { if (!manual) $("play").open = true; };
choices("languages", languages, project);
choices("catalog", samples, select);
range.oninput = render;
$("testLabel").oninput = render;
$("reset").onclick = () => {
  if (samples[sample][0] === columns)
    $("testLabel").value = $("testLabel").defaultValue;
  select(sample);
};
select(0);
translate();
$("save").hidden = true;
try {
  const { Tidal } = await import("./runtime/index.js");
  const embedded = $("embeddedCore");
  const bytes = embedded
    ? Uint8Array.from(atob(embedded.textContent), (c) => c.charCodeAt(0))
    : undefined;
  const core = bytes ? await WebAssembly.compile(bytes) : undefined;
  const open = (cols, rows) => Tidal.create(cols, rows, core);
  ui = await open(60, 16);
  updateWorkbench = workbench(open, local, file);
  render();
  $("status").textContent = "Wasm · 60 × 16";
  $("save").hidden = false;
} catch (error) {
  console.error(error);
  failed = true;
  ui = null;
  $("stage").textContent = local("WebAssembly is unavailable.", "WebAssembly を利用できません。");
  translate();
}
