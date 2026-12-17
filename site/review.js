const $ = (id) => document.getElementById(id);

// A valid two-file patch. Both layouts, search, clipping, hunk selection and
// hit testing go through the same DiffView that ships with the JS binding.
const patch = `--- a/src/trail.zig
+++ b/src/trail.zig
@@ -8,10 +8,12 @@
 const Point = struct { x: f32, y: f32 };
 const ink = 0x12333b;
-const paper = 0xffffff;
+const paper = 0xfff9df;
+const vermilion = 0xd13e18;

 fn trail(c: Canvas, path: []const Point) void {
     for (path[1..], 1..) |b, i| {
         const a = path[i - 1];
-        line(c, a, b, 4, ink);
+        line(c, a, b, 10, paper);
+        line(c, a, b,  6, vermilion);
     }
 }
@@ -29,6 +31,7 @@
 const route = [_]Point{
     .{ .x = 134, .y = 346 },
-    .{ .x = 320, .y = 132 },
+    .{ .x = 302, .y = 217 },
+    .{ .x = 381, .y = 190 },
     .{ .x = 719, .y = 214 },
     .{ .x = 1113, .y = 101 },
 };
--- a/maps/alder.txt
+++ b/maps/alder.txt
@@ -1,5 +1,6 @@
 Alder Inlet
 Ferry landing
-Pine Hill
+Pine Hill bypass
+Lookout
 Saddle
 East light
`.replaceAll("\n\n", "\n \n");

export async function review(open, t) {
  $("diff").innerHTML = `
    <div class="viewport"><img id="patch" tabindex="0"></div>
    <div class="console">
      <button id="layout"></button>
      <button id="previous">↑</button>
      <button id="next">↓</button>
      <input type="search" id="query" autocomplete="off" spellcheck="false">
      <span class="hint"></span>
    </div>`;
  const img = $("patch"),
    query = $("query");
  const ui = await open(120, 25);
  const diff = ui.diffView(patch);
  let split = true,
    match = true;
  const theme = {
    bg: 0x0b1922,
    fg: 0xdbe7eb,
    accent: 0x8fe4c3,
    muted: 0x88a3ac,
    edge: 0x29414a,
    surface: 0x172e39,
  };
  function describe() {
    $("layout").textContent = diff.info.split ? t("Unified", "一列にする") : t("Split", "左右に分割");
    $("previous").setAttribute("aria-label", t("Previous hunk", "前の変更"));
    $("next").setAttribute("aria-label", t("Next hunk", "次の変更"));
    query.placeholder = t("Find in patch", "差分を検索");
    query.setAttribute("aria-label", query.placeholder);
    $("diff").querySelector(".hint").textContent = match
      ? t("Select a line or use ↑ ↓", "行をクリック、または ↑ ↓ で移動")
      : t("No match", "該当なし");
    const info = diff.info;
    return info.hunk + 1 + " / " + info.hunks + "   ·   +" + info.additions + "  −" + info.deletions;
  }
  function draw() {
    ui.clear(theme.bg);
    diff.draw(ui, { theme });
    img.src = "data:image/svg+xml;charset=utf-8," + encodeURIComponent(ui.snapshotSvg());
    img.alt = ui.snapshot();
    if (!$("diff").hidden) $("demoStatus").textContent = describe();
  }
  function resize() {
    if ($("diff").hidden) return;
    const width = img.parentElement.clientWidth;
    const cols = Math.max(38, Math.min(128, Math.floor(width / (width < 550 ? 7.5 : 9))));
    const rows = Math.max(10, Math.round(((cols / 2) * img.parentElement.clientHeight) / width));
    ui.resize(cols, rows);
    $("layout").hidden = cols < 76;
    diff.setSplit(split && !$("layout").hidden);
    draw();
  }
  new ResizeObserver(resize).observe(img.parentElement);
  $("layout").onclick = () => {
    split = !split;
    resize();
  };
  function hunk(step) {
    const { hunk, hunks, rows } = diff.info;
    for (let i = 0; i < rows; i++) {
      if (diff.row(i).hunk === (hunk + hunks + step) % hunks) {
        diff.selectRow(i);
        draw();
        return;
      }
    }
  }
  $("previous").onclick = () => hunk(-1);
  $("next").onclick = () => hunk(1);
  img.onkeydown = (e) => {
    const code = {
      ArrowUp: "up",
      ArrowDown: "down",
      ArrowLeft: "left",
      ArrowRight: "right",
      Home: "home",
      End: "end",
    }[e.key];
    if (!code) return;
    e.preventDefault();
    diff.handle({ type: "key", code });
    draw();
  };
  img.onclick = (e) => {
    const rect = img.getBoundingClientRect();
    diff.selectAt(
      Math.floor(((e.clientX - rect.left) * ui.width) / rect.width),
      Math.floor(((e.clientY - rect.top) * ui.height) / rect.height),
    );
    draw();
  };
  function search(backward) {
    if (!query.value) diff.clearMatch();
    match = !query.value || diff.find(query.value, backward);
    query.setAttribute("aria-invalid", String(!match));
    draw();
  }
  query.oninput = () => search(false);
  query.onkeydown = (e) => {
    if (e.key === "Enter") search(e.shiftKey);
  };
  return { describe, resize };
}
