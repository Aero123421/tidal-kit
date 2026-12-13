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
const decoder = new TextDecoder();
const segmenter = new Intl.Segmenter("ja", { granularity: "grapheme" });
const bits = [1, 2, 4, 64, 8, 16, 32, 128];

// Read the CUP, SGR reset, RGB, horizontal UTF-8, Braille and block subset
// actually emitted by the three sketches. Only changed cells reach Canvas.
function consume(frame) {
  let x = 0, y = 0, fg = "#fff", back = "#000";
  ctx.font = '16px "DejaVu Sans Mono",monospace';
  ctx.textBaseline = "middle";
  for (const match of decoder.decode(frame).matchAll(/\x1b\[([0-9;]+)([Hm])|([^\x1b]+)/gu)) {
    if (match[2]) {
      const p = match[1].split(";").map(Number);
      if (match[2] === "H") { [y, x] = p.map(n => n - 1); continue; }
      for (let i = 0; i < p.length; i++) {
        if (p[i] === 0) { fg = "#fff"; back = "#000"; }
        else if ((p[i] === 38 || p[i] === 48) && p[i+1] === 2) {
          const color = "rgb(" + p.slice(i+2,i+5).join(",") + ")";
          if (p[i] === 38) fg = color;
          else back = color;
          i += 4;
        }
      }
    } else {
      const value = match[3], plain = /^[\x20-\x7e\u2500-\u28ff]+$/u.test(value);
      for (const item of plain ? value : segmenter.segment(value)) {
        const ch = plain ? item : item.segment, width = plain ? 1 : ui.measure(ch);
        const X = x * 10, Y = y * 20, cp = ch.codePointAt(0);
        ctx.fillStyle = back;
        ctx.fillRect(X, Y, width * 10, 20);
        ctx.fillStyle = fg;
        if (cp >= 0x2800 && cp < 0x2900) {
          for (let j = 0; j < 8; j++) if (cp & bits[j]) {
            ctx.fillRect(X + 1 + (j >> 2) * 5, Y + 1 + (j % 4) * 5, 3, 3);
          }
        } else if (cp >= 0x2588 && cp <= 0x258f) ctx.fillRect(X, Y, (0x2590 - cp) * 1.25, 20);
        else if (ch !== " ") ctx.fillText(ch, X, Y + 11, width * 10);
        x += width;
      }
    }
  }
}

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

function paintScene(ui, settings, time, paused) {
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
  sketch(ui, w, h, time, amount, colors);
  ui.text(2, h - 3, meter, { fg: muted, bg });
  ui.progress(14, h - 3, w - 23, amount, { fg, bg: 0x222c41 });
  ui.text(w - 6, h - 3, Math.round(amount * 100) + "%", { fg, bg });
}

const scenes = [
  { sketch: signal, title: "Signal Studio", meter: "AMPLITUDE", label: ["振幅", "Amplitude"], desc: ["点字で描画した波形", "Waveform drawn with braille cells"] },
  { sketch: orbit, title: "Orbital Motion", meter: "TILT", label: ["軌道の傾き", "Orbital tilt"], desc: ["回転する惑星と衛星の軌道", "A spinning planet and orbiting satellites"] },
  { sketch: bars, title: "Progress Bars", meter: "MAX LOAD", label: ["最大負荷", "Maximum load"], desc: ["各地域の通信負荷と応答時間のシミュレーション", "Simulated network load and response times by region"] },
];
let mode = 0, palette = 0, time = 0, prev = 0, stats = 0, animation = 0;
let customTitle = false, paused = matchMedia("(prefers-reduced-motion: reduce)").matches;
let settings;

// Stringify the title as data, including directional controls that could
// otherwise make copied source misleading. Never execute preview text.
function sample({ title, sketch, colors, speed, amount, meter }) {
  const quote = JSON.stringify(title).replace(/[\u061c\u200e\u200f\u2028-\u202e\u2066-\u2069]/gu,
    ch => "\\u" + ch.codePointAt(0).toString(16).padStart(4, "0"));
  const imports = sketch === bars ? "runApp, column, row, text, progress" : "runApp";
  return [
    'import { ' + imports + ' } from "tidal-kit";',
    '',
    'const settings = {',
    '  title: ' + quote + ',',
    '  sketch: ' + sketch.name + ',',
    '  colors: [' + colors.map(c => "0x" + hex(c)).join(", ") + '],',
    '  speed: ' + speed + ', amount: ' + amount + ', meter: "' + meter + '",',
    '};',
    '',
    sketch.toString(),
    '',
    paintScene.toString(),
    '',
    'await runApp({',
    '  fps: 30,',
    '  draw(ui, { time }) {',
    '    paintScene(ui, settings, time * settings.speed, false);',
    '  },',
    '});',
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
  paintScene(ui, settings, time, paused);
  const frame = ui.render(), ms = performance.now() - start;
  consume(frame);
  if (paused || performance.now() - stats > 200 || !stats) {
    stats = performance.now();
    $("#bytes").textContent = frame.length + " B";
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
  canvas.setAttribute("aria-label", language(...scene.desc));
  $("#amount").textContent = language(...scene.label);
}
document.addEventListener("languagechange", updateLabels);

function sync() {
  const first = !settings, scene = scenes[mode];
  if (!customTitle) $("#label").value = "TIDAL  /  " + scene.title;
  settings = {
    title: $("#label").value, colors: colors[palette], sketch: scene.sketch,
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
$("#pause").onclick = () => { paused = !paused; playback(); };
$("#step").onclick = () => {
  paused = true;
  time += settings.speed / 30;
  playback();
};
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
  const width = canvas.clientWidth < 490 ? 42 : canvas.clientWidth < 710 ? 66 : 86;
  const height = width === 42 ? 18 : 22;
  if (ui.width === width && ui.height === height) return;
  ui.resize(width, height);
  ui.invalidate();
  canvas.width = width * 20;
  canvas.height = height * 40;
  ctx.setTransform(2, 0, 0, 2, 0, 0);
  $("#res").textContent = width + " × " + height;
  stats = 0;
  if (settings) draw();
}
window.addEventListener("resize", size);
document.addEventListener("visibilitychange", playback);
size();
sync();
}
