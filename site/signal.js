const $ = (id) => document.getElementById(id);

// Project successive wave fronts on the 2 × 4 subpixel grid. Near crests
// obscure distant ones. The browser only paints the dots set by Tidal.
const palette = [0x4ca9b6, 0x71d8d4, 0xa7f5d5, 0xe1f9cf, 0xffba86, 0xf98460];
function waves(ui, phase, amplitude) {
  const w = ui.width * 2,
    h = ui.height * 4;
  const horizon = new Float32Array(w).fill(h);
  const sea = 0x071822;
  ui.clear(sea);
  for (let z = 0; z < 38; z++) {
    const d = z / 37;
    const color = palette[Math.floor(d * (palette.length - 0.01))];
    let last;
    for (let x = 0; x < w; x++) {
      const u = x / w;
      const swell =
        Math.sin(u * 13 + phase + d * 5) * 0.62 +
        Math.cos(u * 19 - d * 9 - phase * 0.57) * 0.29 +
        Math.sin(u * 26 + d * 9 + phase * 0.28) * 0.09;
      const envelope = Math.exp(-((u - 0.5) ** 2) * 10);
      const y = Math.round(h * (0.84 - d * 0.62 - amplitude * envelope * swell * 0.164));
      if (y < horizon[x]) {
        const px = last === undefined ? x : x - 1;
        ui.line(px, last ?? y, x, y, color);
        last = y;
        horizon[x] = y;
      } else last = undefined;
    }
  }
}
export async function signal(open, t) {
  $("wasm").innerHTML = `
    <div class="viewport"><canvas id="waves" role="img" tabindex="0"></canvas></div>
    <div class="console">
      <button id="motion"></button>
      <label for="height"></label><input id="height" type="range" min="0" max="100" value="74">
      <button id="export">SVG ↓</button>
    </div>`;
  const ui = await open(152, 32);
  const canvas = $("waves"),
    context = canvas.getContext("2d", { alpha: false });
  const motion = matchMedia("(prefers-reduced-motion: reduce)");
  const dots = [1, 2, 4, 64, 8, 16, 32, 128];
  let playing = !motion.matches,
    visible = false,
    id = 0,
    phase = 0,
    last = 0;
  function draw() {
    waves(ui, phase, Number($("height").value) / 100);
    const lines = ui.snapshot().split("\n");
    context.fillStyle = "#071822";
    context.fillRect(0, 0, canvas.width, canvas.height);
    for (let row = 0; row < ui.height; row++) {
      for (let col = 0; col < ui.width; col++) {
        const mask = lines[row].charCodeAt(col) - 0x2800;
        if (!(mask > 0)) continue;
        context.fillStyle = "#" + ui.cellAt(col, row).fg.toString(16).padStart(6, "0");
        for (let b = 0; b < 8; b++) {
          if (!(mask & dots[b])) continue;
          context.fillRect(col * 10 + (b >> 2) * 5 + 1, row * 20 + (b & 3) * 5 + 1, 3, 3);
        }
      }
    }
  }
  function tick(now) {
    if (now - last >= 1000 / 30 - 1) {
      phase += Math.min(now - last, 70) * 0.00098;
      last = now;
      draw();
    }
    id = requestAnimationFrame(tick);
  }
  function sync() {
    cancelAnimationFrame(id);
    if (playing && visible && !scrub && !document.hidden && !$("wasm").hidden)
      id = requestAnimationFrame(tick);
    $("motion").textContent = playing ? t("Pause", "一時停止") : t("Play", "再生");
  }
  function describe() {
    $("wasm").querySelector("label").textContent = t("Amplitude", "振幅");
    canvas.setAttribute(
      "aria-label",
      t(
        "Braille waves. Drag or use left and right arrows to change phase.",
        "点字の波形。ドラッグまたは左右キーで位相を変更",
      ),
    );
    sync();
    return ui.width + " × " + ui.height + t(" Braille cells", " 点字セル");
  }
  function resize() {
    if ($("wasm").hidden) return;
    const cols = Math.max(64, Math.min(160, Math.round(canvas.clientWidth / 7)));
    const rows = Math.round((cols * canvas.clientHeight) / canvas.clientWidth / 2);
    ui.resize(cols, rows);
    canvas.width = cols * 10;
    canvas.height = rows * 20;
    draw();
    canvas.dataset.ready = "true";
    $("demoStatus").textContent = describe();
  }
  new ResizeObserver(resize).observe(canvas.parentElement);
  new IntersectionObserver(([entry]) => {
    visible = entry.isIntersecting;
    sync();
  }).observe(canvas);
  document.addEventListener("visibilitychange", sync);
  motion.onchange = () => {
    playing = !motion.matches;
    sync();
  };
  $("motion").onclick = () => {
    playing = !playing;
    sync();
  };
  $("height").oninput = () => {
    $("height").style.setProperty("--level", $("height").value + "%");
    draw();
  };
  // The canvas can also be scrubbed while paused or in reduced-motion mode.
  let scrub;
  canvas.onpointerdown = (event) => {
    if (!event.isPrimary || event.button !== 0) return;
    canvas.setPointerCapture(event.pointerId);
    scrub = { x: event.clientX, phase };
    sync();
  };
  canvas.onpointermove = (event) => {
    if (!scrub || !canvas.hasPointerCapture(event.pointerId)) return;
    phase = scrub.phase + ((scrub.x - event.clientX) / canvas.clientWidth) * Math.PI * 3;
    draw();
  };
  canvas.onlostpointercapture = () => {
    scrub = null;
    sync();
  };
  canvas.onkeydown = (event) => {
    if (event.key !== "ArrowLeft" && event.key !== "ArrowRight") return;
    event.preventDefault();
    phase += event.key === "ArrowLeft" ? -0.2 : 0.2;
    draw();
  };
  $("export").onclick = () => {
    const link = document.createElement("a");
    link.download = "tidal-signal.svg";
    link.href = URL.createObjectURL(
      new Blob([ui.snapshotSvg({ vectorDots: true })], { type: "image/svg+xml" }),
    );
    link.click();
    setTimeout(() => URL.revokeObjectURL(link.href), 30000);
  };
  return { describe, resize, sync };
}
