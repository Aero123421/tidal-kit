const ui = await loadWasm(() => Tidal.create(80, 24, Uint8Array.from(atob("WASM_BYTES"), c => c.charCodeAt(0))));
if (ui) {
const $ = sel => document.querySelector(sel);
const canvas = $("canvas"), ctx = canvas.getContext("2d");
const colors = [
  [0x65ead9, 0x5899fc, 0x9874f1],
  [0xffc77b, 0xff7875, 0xc261c5],
  [0xd4fc87, 0x61d6a5, 0x4580ae],
];
const hex = c => c.toString(16).padStart(6, "0");
const screenView = new CanvasRenderer(ctx, { fontFamily: '"DejaVu Sans Mono", monospace', fontScale: .8 });

// Keep the sketches self-contained. The preview and the Node samples use
// these exact functions so that edits to the demo also update copied code.
function signal(ui, w, h, time, amount, [light, mid, dark]) {
  const width = (w - 4) * 2, height = (h - 7) * 4;
  for (let layer = 20; layer >= 0; layer--) {
    const z = layer / 20;
    const fg = z < 0.28 ? light : z < 0.66 ? mid : dark;
    let last;
    for (let i = 0; i < width; i++) {
      const t = i / width;
      const wave = Math.sin(t * 9.6 - time + z * 4)
        + 0.37 * Math.sin(t * 16 + time * 1.4 - z * 3.5)
        + 0.24 * Math.cos(t * 30 - time * 1.3);
      const y = 0.62 - 0.23 * z + amount * 0.21 * wave * Math.sin(Math.PI * t);
      const next = Math.round(12 + height * y);
      if (i) ui.line(3 + i, last, 4 + i, next, fg);
      last = next;
    }
  }
}

function orbit(ui, w, h, time, amount, [light, mid, dark]) {
  const { sin, cos, round, PI } = Math;
  const tau = 2 * PI, height = (h - 7) * 4;
  const radius = Math.min(height * 0.38, w * 0.47);
  const tilt = amount * 0.63, lines = [];
  function segment(a, b, fg) {
    const [x, y] = a, [x1, y1] = b;
    lines.push({ op: "line", x, y, x1, y1, fg });
  }
  function point(x, y) {
    return [round(w + x), round(12 + height / 2 + y)];
  }
  // Orthographic projection. Show only the near side of each meridian.
  function globe(lon, lat) {
    const x = cos(lat) * cos(lon), z = cos(lat) * sin(lon);
    const y = sin(lat) * cos(0.35) + z * sin(0.35);
    if (z * cos(0.35) < sin(lat) * sin(0.35)) return null;
    return point(radius * (x * cos(tilt) + y * sin(tilt)),
                 radius * (y * cos(tilt) - x * sin(tilt)));
  }
  function curve(project, fg) {
    let last;
    for (let i = 0; i <= 96; i++) {
      const next = project(tau * i / 96);
      if (last && next) segment(last, next, fg);
      last = next;
    }
  }
  for (let j = 0; j < 16; j++) {
    const lon = time * 0.6 + tau * j / 16;
    curve(t => globe(lon, t / 2 - PI / 2), mid);
  }
  for (let j = -4; j <= 4; j++) {
    curve(t => globe(t, PI * j / 10), j ? mid : light);
  }
  curve(t => point(radius * cos(t), radius * sin(t)), light);

  // Tilted orbits with two moving satellites. Hide each far arc behind the globe.
  for (let band = 0; band < 2; band++) {
    function path(t) {
      const x = (w - 5) * (1 - band * 0.22) * cos(t);
      const y = height * ((0.20 - band * 0.07) * sin(t) - 0.27 * amount * cos(t));
      if (sin(t) < 0 && x * x + y * y < radius * radius) return null;
      return point(x, y);
    }
    curve(path, band ? dark : light);
    const moon = path(time * (0.9 + band * 0.5) + 0.53 + band * PI);
    if (moon) {
      const [x, y] = moon;
      for (let d = -2; d <= 2; d++) {
        const r = Math.abs(d) === 2 ? 1 : 2;
        segment([x - r, y + d], [x + r, y + d], 0xf1f6ff);
      }
    }
  }
  // Bound the work of each call even on very large terminal grids.
  for (let i = 0; i < lines.length; i += 512) ui.batch(lines.slice(i, i + 512));
}

function bars(ui, w, h, time, amount, [light, mid, dark]) {
  const bg = 0x0b101a, muted = 0x9ba8c3;
  const sites = ["Tokyo", "Osaka", "Seoul", "Taipei", "Paris", "Sydney", "London"];
  const count = Math.min(sites.length, Math.floor((h - 8) / 2));
  const rows = [row({ gap: 2, height: 1, fg: muted },
    text("REGION", { width: 8 }), text("TRAFFIC", { flex: 1 }),
    text("LOAD", { width: 5, align: "right" }), text("RTT", { width: 6, align: "right" }),
  )];
  for (let i = 0; i < count; i++) {
    const t = time * (1 + i / 8) + i * 2.3;
    const load = amount * (0.56 + 0.31 * Math.sin(t) + 0.12 * Math.cos(t * 2));
    const fg = load > 0.69 ? light : load > 0.37 ? mid : dark;
    const ms = Math.round(6 + 84 * load * load + i * 7);
    rows.push(row({ gap: 2, height: 1 },
      text(sites[i], { width: 8, fg: 0xe1e9fa }),
      progress(load, { flex: 1, fg, bg: 0x222c41 }),
      text(Math.round(load * 100) + "%", { width: 5, fg, align: "right" }),
      text(ms + "ms", { width: 6, fg: muted, align: "right" }),
    ));
  }
  ui.draw(column({ bg, gap: 1 }, ...rows), { x: 2, y: 3, width: w - 4, height: h - 7 });
}

function paintScene(ui, settings, time, paused, pressed = null) {
  const { title, sketch, colors, amount, meter } = settings;
  const w = Math.min(ui.width, 180), h = Math.min(ui.height, 56);
  const fg = colors[0], bg = 0x0b101a, muted = 0x9ba8c3;
  ui.clear(bg);
  if (w < 38 || h < 17) {
    ui.text(0, 0, "38 x 17 minimum", { fg, bg });
    return;
  }
  ui.text(2, 1, title, { fg, bg, maxWidth: w - 15 });
  ui.text(w - 8, 1, paused ? "PAUSED" : "ONLINE", { fg: muted, bg });
  const rows = settings.variant === "floating" ? 3 : settings.variant === "toolbar" ? 2 : 1;
  const y = h - rows;
  sketch(ui, w, y + 1, time, amount, colors);
  ui.text(2, y - 2, meter, { fg: muted, bg });
  ui.progress(14, y - 2, w - 23, amount, { fg, bg: 0x222c41 });
  ui.text(w - 6, y - 2, Math.round(amount * 100) + "%", { fg, bg });
  const layout = ui.hintBar([
    { key: "Space", label: paused ? "Play" : "Pause" },
    { key: "→", label: "Step" },
    { key: "0", label: "Reset" },
  ], {
    x: 2, y, width: w - 4, height: rows, variant: settings.variant,
    reserve: [settings.variant === "toolbar" ? 5 : 11],
    theme: { bg, muted, accent: fg }, primary: 0, trailing: 2, pressed,
  });
  return { x: 2, y, layout };
}

const scenes = [
  { sketch: signal, title: "Signal Studio", meter: "AMPLITUDE", label: ["振幅", "Amplitude"], desc: ["点字で描画した波形", "Waveform drawn with braille cells"] },
  { sketch: orbit, title: "Orbital Motion", meter: "TILT", label: ["軌道の傾き", "Orbital tilt"], desc: ["回転する惑星と衛星の軌道", "A spinning planet and orbiting satellites"] },
  { sketch: bars, title: "Progress Bars", meter: "MAX LOAD", label: ["最大負荷", "Maximum load"], desc: ["各地域の通信負荷と応答時間のシミュレーション", "Simulated network load and response times by region"] },
];
let mode = 0, palette = 0, time = 0, prev = 0, stats = 0, animation = 0;
const motion = matchMedia("(prefers-reduced-motion: reduce)");
let customTitle = false, paused = motion.matches;
let settings, bar, hold;

// Included verbatim in the terminal sample. Use the last painted layout for input.
function terminal(settings) {
  let time = 0, paused, bar, revision, pressed = null, focused = true;

  function activate(index) {
    if (index === 0) paused = !paused;
    else {
      paused = true;
      time = index === 1 ? time + settings.speed / 30 : 0;
    }
  }

  return {
    mouse: true, focus: true, fps: 30, animating: () => !paused,
    draw(ui, { delta, reducedMotion }) {
      paused ??= reducedMotion;
      if (!paused) time += delta * settings.speed;
      if (revision !== ui.sizeRevision) pressed = null;
      revision = ui.sizeRevision;
      bar = paintScene(ui, settings, time, paused, pressed);
    },
    onEvent(event, { stop }) {
      if (event.type === "focus") focused = event.focused;
      // Some terminals do not name the button on release.
      const release = event.kind === "release" && event.button === "none";
      if (event.type === "mouse" && focused && !event.cancelled && bar && (event.button === "left" || release)) {
        const hit = bar.layout.hit(event.x - bar.x, event.y - bar.y);
        if (event.kind === "press") pressed = hit;
        else if (hit !== pressed) pressed = null;
        else if (event.kind === "release" && pressed !== null) {
          pressed = null;
          activate(hit);
        }
        return;
      }
      // Focus changes, paste, cancelled drags and keys all end a hold.
      pressed = null;
      if (event.type !== "key" || event.alt || event.ctrl) return;
      if (event.code === "escape" || event.text === "q" || event.text === "Q") stop();
      else if (event.text === " ") activate(0);
      else if (event.code === "right") activate(1);
      else if (event.text === "0") activate(2);
    },
  };
}

// Stringify the title as data, including directional controls that could
// otherwise make copied source misleading. Never execute preview text.
function sample({ title, sketch, colors, speed, amount, meter, variant }) {
  const quote = JSON.stringify(title).replace(/[\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]/gu,
    ch => "\\u" + ch.codePointAt(0).toString(16).padStart(4, "0"));
  const imports = sketch === bars ? "runApp, column, row, text, progress" : "runApp";
  return [
    'import { ' + imports + ' } from "tidal-kit";',
    '',
    'const settings = {',
    '  title: ' + quote + ',',
    '  sketch: ' + sketch.name + ',',
    '  variant: ' + JSON.stringify(variant) + ',',
    '  colors: [' + colors.map(c => "0x" + hex(c)).join(", ") + '],',
    '  speed: ' + speed + ', amount: ' + amount + ', meter: "' + meter + '",',
    '};',
    '',
    sketch.toString(),
    '',
    paintScene.toString(),
    '',
    terminal.toString(),
    '',
    'await runApp(terminal(settings));',
  ].join("\n");
}

function preview(source) {
  const code = $("#code"), fragment = document.createDocumentFragment();
  const pattern = /(\/\/[^\n]*)|("(?:[^"\\]|\\.)*")|\b(const|let|if|else|for|return|function|of|import|from|await|false|null)\b|\b(0x[\da-f]+|\d+(?:\.\d+)?)\b/gu;
  let offset = 0;
  for (const match of source.matchAll(pattern)) {
    fragment.append(source.slice(offset, match.index));
    const token = document.createElement("span");
    token.className = match[1] ? "comment" : match[2] ? "str" : match[3] ? "kw" : "num";
    token.textContent = match[0];
    fragment.append(token);
    offset = match.index + match[0].length;
  }
  fragment.append(source.slice(offset));
  code.replaceChildren(fragment);
}

function draw() {
  const start = performance.now();
  bar = paintScene(ui, settings, time, paused, hold?.index);
  const bytes = screenView.present(ui), ms = performance.now() - start;
  if (paused || performance.now() - stats > 200 || !stats) {
    stats = performance.now();
    $("#bytes").textContent = bytes + " B";
    $("#timing").textContent = ms.toFixed(2) + " ms";
  }
}

function tick(now) {
  if (now - prev >= 1000 / 30 - 1) {
    time += Math.min((now - prev) / 1000, 0.1) * settings.speed;
    draw();
    prev = now;
  }
  animation = requestAnimationFrame(tick);
}

function playback() {
  hold = null;
  if (animation) cancelAnimationFrame(animation);
  animation = 0;
  updateLabels();
  $("#status").textContent = paused ? "PAUSED" : "LIVE";
  stats = 0;
  draw();
  if (!paused && !document.hidden) {
    prev = performance.now();
    animation = requestAnimationFrame(tick);
  }
}

function updateLabels() {
  const scene = scenes[mode];
  $("#pause").textContent = paused ? language("再生", "Play") : language("一時停止", "Pause");
  canvas.setAttribute("aria-label", language(...scene.desc) + language(
    "。Space で再生・一時停止、右矢印で 1 コマ進み、0 でリセット。",
    ". Space plays or pauses, right arrow steps, 0 resets."));
  $("#amount").textContent = language(...scene.label);
}
document.addEventListener("languagechange", updateLabels);

function sync() {
  const first = !settings, scene = scenes[mode];
  if (!customTitle) $("#label").value = "TIDAL  /  " + scene.title;
  settings = {
    title: $("#label").value, variant: $("#variant").value, colors: colors[palette], sketch: scene.sketch,
    speed: +$("#speed").value, amount: +$("#height").value / 100, meter: scene.meter,
  };
  document.documentElement.style.setProperty("--accent", "#" + hex(settings.colors[0]));
  updateLabels();
  $("#rate").textContent = settings.speed.toFixed(2) + "×";
  $("#percent").textContent = $("#height").value + "%";
  preview(sample(settings));
  stats = 0;
  if (first) playback();
  else draw();
}

function group(selector, choose) {
  const buttons = document.querySelectorAll(selector);
  buttons.forEach((button, i) => button.onclick = () => {
    choose(i);
    buttons.forEach((el, n) => el.setAttribute("aria-pressed", String(i === n)));
    sync();
  });
}
group(".modes button", i => {
  mode = i;
  $("#code").scrollTo(0, 0);
});
group(".palettes button", i => { palette = i; });
$("#label").oninput = () => { customTitle = true; sync(); };
$("#height").oninput = $("#speed").oninput = sync;
$("#variant").onchange = sync;

function activate(index) {
  if (index === 0) paused = !paused;
  else {
    paused = true;
    time = index === 1 ? time + settings.speed / 30 : 0;
  }
  playback();
}
const keys = [" ", "ArrowRight", "0"];
document.querySelectorAll(".transport button").forEach((button, i) => {
  button.onclick = () => activate(i);
});
canvas.onkeydown = event => {
  if (event.altKey || event.ctrlKey || event.metaKey || event.isComposing) return;
  const index = keys.indexOf(event.key);
  if (index < 0) return;
  event.preventDefault();
  cancelHold();
  if (!event.repeat || index === 1) activate(index);
};

function hit(event) {
  const box = canvas.getBoundingClientRect();
  const point = screenView.point((event.clientX - box.left) * canvas.width / box.width,
                                 (event.clientY - box.top) * canvas.height / box.height);
  return point && bar ? bar.layout.hit(point.x - bar.x, point.y - bar.y) : null;
}
function cancelHold() {
  if (!hold) return;
  hold = null;
  draw();
}
canvas.onpointerdown = event => {
  if (!event.isPrimary || event.button !== 0) return;
  canvas.focus({ preventScroll: true });
  const index = hit(event);
  if (index === null) return;
  canvas.setPointerCapture(event.pointerId);
  hold = { index, id: event.pointerId };
  draw();
};
canvas.onpointermove = event => {
  const index = hit(event);
  canvas.style.cursor = index === null ? "" : "pointer";
  if (hold?.id === event.pointerId && hold.index !== index) cancelHold();
};
canvas.onpointerup = event => {
  if (hold?.id !== event.pointerId) return;
  if (hit(event) !== hold.index) return cancelHold();
  const { index } = hold;
  hold = null;
  activate(index);
};
canvas.onpointercancel = canvas.onlostpointercapture = canvas.onblur = cancelHold;
window.addEventListener("blur", cancelHold);
$("#copy").onclick = async () => {
  try {
    await navigator.clipboard.writeText($("#code").textContent);
    $("#copy").textContent = language("コピー済み", "Copied");
  } catch {
    const range = document.createRange();
    range.selectNodeContents($("#code"));
    const selection = getSelection();
    selection.removeAllRanges();
    selection.addRange(range);
    $("#copy").textContent = language("選択済み", "Selected");
  }
  setTimeout(() => { $("#copy").textContent = language("コピー", "Copy"); }, 1400);
};

function size() {
  cancelHold();
  const width = canvas.clientWidth < 490 ? 42 : canvas.clientWidth < 710 ? 66 : 86;
  const height = width === 42 ? 18 : 22;
  if (ui.width === width && ui.height === height) return;
  ui.resize(width, height);
  ui.invalidate();
  canvas.width = width * 20;
  canvas.height = height * 40;
  screenView.invalidate();
  $("#res").textContent = width + " × " + height;
  stats = 0;
  if (settings) draw();
}
window.addEventListener("resize", size);
document.addEventListener("visibilitychange", playback);
motion.addEventListener("change", () => {
  if (motion.matches && !paused) {
    paused = true;
    playback();
  }
});
size();
sync();
}
