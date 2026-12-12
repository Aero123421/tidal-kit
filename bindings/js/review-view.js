// A self-contained, offline review. The only embedded input is PNG data
// encoded as Base64 plus escaped basenames. No event log or source paths.
import { writeFile } from "node:fs/promises";
import { basename } from "node:path";
import { createHash } from "node:crypto";
import { PixelSurface } from "tidal-kit/pixels";

const style = `
:root{--paper:#f7f6f1;--ink:#20241f;--line:#d4d3cb;--mute:#666961;--red:#b0381f}
*{box-sizing:border-box}
body{margin:0;color:var(--ink);background:var(--paper);font:14px/1.4 system-ui,sans-serif}
button,select{color:inherit;font:inherit;background:transparent;cursor:pointer;border:0;border-radius:0}
button{padding:8px 13px;white-space:nowrap}
button:hover,select:hover{background:#e9e7df}
button[aria-pressed=true]{background:var(--ink);color:white}
button:focus-visible,select:focus-visible,.pane:focus-visible{outline:2px solid var(--red);outline-offset:2px}
header,nav,.meta,footer,.title,.tools{display:flex;align-items:center}
header,footer,.meta{justify-content:space-between}
header{padding:15px 2.1vw;border-bottom:1px solid var(--line);gap:12px}
.title{gap:10px;white-space:nowrap;font-weight:640;font-size:18px;letter-spacing:-.5px}
.mark{display:inline-block;width:20px;height:20px;background:var(--red);border-radius:50%}
.divider{color:#a3a298;font-size:15px;font-weight:400;margin:0 4px}
.tools{gap:16px}
nav{gap:1px}
.tools nav+nav{padding-left:16px;border-left:1px solid var(--line)}
main{display:grid;gap:clamp(14px,2vw,42px);margin:0 2.1vw;grid-template-columns:var(--split,3fr 1fr)}
main.single{grid-template-columns:1fr}
section{min-width:0;display:flex;flex-direction:column}
.meta{height:54px;gap:10px;font:13px ui-monospace,monospace}
.meta span{white-space:nowrap;color:var(--mute)}
select{padding:6px 4px;max-width:60%;min-width:0;font-weight:600}
.pane{height:calc(100vh - 181px);height:calc(100dvh - 181px);min-height:250px;overflow:auto;display:flex;position:relative;background:#e5e4dd;outline:1px solid #c9c8bf;outline-offset:-1px}
img{display:block;margin:auto;max-width:100%;max-height:100%;width:auto;height:auto;user-select:none;-webkit-user-drag:none}
body:not([data-zoom="0"]) img{max-width:none;max-height:none;flex:none}
body[data-zoom="2"] img{width:var(--double)}
body[data-zoom="3"] img{width:100%}
body:not([data-zoom="0"]) .pane{cursor:grab}
.pane.moving{cursor:grabbing!important}
footer{padding:15px 2.1vw 12px;color:var(--mute);font-size:12px;gap:16px}
footer span:last-child{font-family:ui-monospace,monospace;white-space:nowrap}
[hidden]{display:none!important}
@media(max-width:850px){
 header{flex-wrap:wrap;padding:12px 3vw}.tools{width:100%;flex-wrap:wrap;justify-content:space-between;gap:6px}
 button{padding:7px 9px;font-size:13px}.tools nav+nav{padding-left:0;border:0}
 main{grid-template-columns:1fr!important;margin:0 3vw;gap:0}
 .pane{height:60vh;height:60dvh}
 body[data-zoom="0"] main:not(.single) .pane{height:auto;min-height:0;max-height:74dvh;aspect-ratio:var(--shape);width:100%}
 body[data-zoom="0"] main:not(.single) img{max-height:74dvh}
 .meta{height:42px}
 main.single .pane{height:calc(100dvh - 200px)}
 footer{padding:14px 3vw}footer span:last-child{display:none}
}
`;

function viewer() {
  const main = document.querySelector("main");
  const data = [...document.querySelectorAll("template")].map(t => t.content.querySelector("img"));
  const panes = Array.from(document.querySelectorAll("section"));
  const pickers = panes.map(box => box.querySelector("select"));
  const pair = document.querySelector("#compare"), single = document.querySelector("#single");
  const sizes = Array.from(document.querySelectorAll("[data-size]"));
  let compare = data.length > 1, zoom = 0;
  function layout() {
    main.classList.toggle("single", !compare);
    panes[1].hidden = !compare;
    pair.setAttribute("aria-pressed", String(compare));
    single.setAttribute("aria-pressed", String(!compare));
    document.body.dataset.zoom = String(zoom);
    for (const button of sizes) button.setAttribute("aria-pressed", String(Number(button.dataset.size) === zoom));
    const ratios = pickers.map(p => {
      const img = data[p.selectedIndex];
      return Number(img.dataset.w) / Number(img.dataset.h);
    });
    const fraction = Math.min(.76, Math.max(.24, ratios[0] / (ratios[0] + ratios[1])));
    main.style.setProperty("--split", fraction + "fr " + (1 - fraction) + "fr");
  }
  function show(i) {
    const src = data[pickers[i].selectedIndex], node = src.cloneNode();
    node.style.setProperty("--double", Number(src.dataset.w) * 2 + "px");
    node.draggable = false;
    const target = panes[i].querySelector(".pane");
    target.style.setProperty("--shape", src.dataset.w + " / " + src.dataset.h);
    target.replaceChildren(node);
    target.scrollTo(0, 0);
    panes[i].querySelector(".meta span").textContent = src.dataset.w + " × " + src.dataset.h;
  }
  for (const [i, select] of pickers.entries()) {
    for (const src of data) select.add(new Option(src.alt));
    select.selectedIndex = Math.min(data.length - 1, i);
    select.addEventListener("change", () => { show(i); layout(); });
    const box = panes[i].querySelector(".pane");
    let held = null;
    box.addEventListener("pointerdown", e => {
      if (e.pointerType !== "mouse" || e.button || !zoom) return;
      held = [e.clientX + box.scrollLeft, e.clientY + box.scrollTop];
      box.setPointerCapture(e.pointerId);
      box.classList.add("moving");
    });
    box.addEventListener("pointermove", e => {
      if (held) box.scrollTo(held[0] - e.clientX, held[1] - e.clientY);
    });
    box.addEventListener("lostpointercapture", () => { held = null; box.classList.remove("moving"); });
    show(i);
  }
  pair.hidden = single.hidden = data.length < 2;
  pair.onclick = () => { compare = true; layout(); };
  single.onclick = () => { compare = false; layout(); };
  for (const button of sizes) button.onclick = () => { zoom = Number(button.dataset.size); layout(); };
  document.addEventListener("keydown", e => {
    if (e.altKey || e.ctrlKey || e.metaKey || e.target.tagName === "SELECT") return;
    if (e.key === "c" && data.length > 1) compare = !compare;
    else if (e.key === "0" || e.key === "1" || e.key === "2") zoom = Number(e.key);
    else if (e.key === "w") zoom = 3;
    else if (e.key === "Escape") zoom = 0;
    else return;
    layout();
  });
  layout();
}

function page(templates) {
  const code = "(" + viewer.toString() + ")()";
  const hash = createHash("sha256").update(code).digest("base64");
  const pane = i => `<section><div class="meta"><select aria-label="画像 ${i}"></select><span></span></div><div class="pane" tabindex="0" aria-label="画像 ${i} の表示領域"></div></section>`;
  return `<!doctype html><html lang="ja"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'sha256-${hash}'; style-src 'unsafe-inline'; img-src data:; base-uri 'none'; form-action 'none'">
<title>Tidal Review</title><style>${style}</style>
<header><div class="title"><i class="mark"></i>Tidal <span class="divider">/</span> Review</div>
<div class="tools"><nav aria-label="表示形式"><button id="single">単独</button><button id="compare">並べて比較</button></nav>
<nav aria-label="倍率"><button data-size="0">全体</button><button data-size="3">幅に合わせる</button><button data-size="1">100%</button><button data-size="2">200%</button></nav></div></header>
<main>${pane(1)}${pane(2)}</main>
<footer><span>ファイル名で切り替え　拡大時はドラッグで移動</span><span>C 比較　 0 全体　 W 幅　 1 原寸　 2 拡大</span></footer>
${templates.join("\n")}
<script>${code}</script></html>`;
}

export async function exportReview(output, paths, readPNG) {
  let total = 0;
  const templates = [];
  const surface = await PixelSurface.create(1, 1);
  try {
    for (const path of paths) {
      let png;
      try {
        png = await readPNG(path);
        total += png.byteLength;
        if (total > 32 * 1024 * 1024) throw new Error("PNG total exceeds 32 MiB");
        // Validate through the final scanline, retaining only a 1px result.
        // Embed the original bytes so zoom and scrolling retain every detail.
        surface.loadPNG(png, { maxWidth: 1, maxHeight: 1, allowTall: true });
      } catch (error) {
        const reason = error.code ? "Cannot read PNG" : error.message;
        throw new Error(`Image ${templates.length + 1} · ${reason}`, { cause: error });
      }
      const hdr = new DataView(png.buffer, png.byteOffset, png.byteLength);
      const name = basename(path).replace(/[\u0000-\u001f\u007f-\u009f]/g, " ")
        .replaceAll("&", "&amp;").replaceAll("<", "&lt;").replaceAll(">", "&gt;").replaceAll('"', "&quot;");
      templates.push(`<template><img alt="${name}" data-w="${hdr.getUint32(16)}" data-h="${hdr.getUint32(20)}" src="data:image/png;base64,${Buffer.from(png.buffer, png.byteOffset, png.byteLength).toString("base64")}"></template>`);
    }
    await writeFile(output, page(templates), { flag:"wx", mode:0o600 });
  } finally { surface.destroy(); }
}
