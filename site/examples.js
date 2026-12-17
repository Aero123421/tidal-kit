// These functions double as copyable examples. Keep each one self-contained.
export function coast(ui, hour) {
  const sky = 0x102831;
  const sun = 0xff805c;
  ui.clear(sky);
  ui.text(3, 1, "NORTH PACIFIC   /   35° N", { fg: 0xa8e5d8, bg: sky });
  ui.text(48, 1, String(hour).padStart(2, "0") + ":00 JST", {
    fg: sun,
    bg: sky,
  });

  // Two square pixels per cell, sampled at the top and bottom.
  function pixel(x, y) {
    const t = (hour - 6) / 12;
    const cx = 10 + 40 * t;
    const cy = 17 - 8 * Math.sin(t * Math.PI);
    const radius = Math.hypot(x - cx, y - cy);
    const ridge = 11 + 6 * Math.sin(x / 13) + 1.6 * Math.cos(x / 3);
    const noise = Math.sin(x * 73 + y * 13);
    if (y >= 18) {
      if (Math.abs(x - cx + noise * 6) < 5 && y % 3)
        return y < 23 ? 0xffb27a : 0xe57859;
      const crest = Math.sin(x / 4 + y + t * 6) + noise * 0.5;
      if (crest > 0.95) return 0x98e3cd;
      return crest > 0 ? 0x349d99 : 0x185662;
    }
    if (y > ridge + noise && x < 27) return 0x215962;
    if (y > 20 - (x - 44) * 0.55 + noise && x > 44) return 0x318780;
    if (radius < 5.7) return y < 14 ? sun : 0xffad76;
    if (y === 17) return 0xffcf93;
    return noise > 0.998 ? 0x75bcbe : sky;
  }
  for (let x = 0; x < 60; x++) {
    for (let y = 4; y < 29; y += 2) {
      ui.text(x, y / 2, "▀", { fg: pixel(x, y), bg: pixel(x, y + 1) });
    }
  }
}

export function progress(ui, percent) {
  const bg = 0x102831;
  ui.clear(bg);
  ui.text(3, 1, "TRANSFER   /   300 MB", { fg: 0xa8e5d8, bg });
  ["coast.png", "harbor.png", "reef.png"].forEach((file, i) => {
    const value = Math.min(100, Math.max(0, percent * 3 - i * 100));
    const y = 4 + i * 4;
    ui.text(3, y, file, { fg: 0xffffff, bg });
    ui.text(53, y, (value + "%").padStart(4), { fg: 0xffae84, bg });
    ui.progress(3, y + 1, 54, value / 100, { fg: 0x84e1c2, bg: 0x284953 });
  });
}

export function panels(ui, width) {
  const bg = 0x102831;
  ui.clear(bg);
  ui.panel(2, 1, width, 14, { fg: 0x84e1c2, bg });
  ui.panel(2 + width, 1, 56 - width, 14, { fg: 0xffae84, bg });
  ui.text(4, 2, "STATIONS", { fg: 0x84e1c2, bg });
  ["Tokyo", "Yokohama", "Hayama", "Atami"].forEach((city, i) => {
    ui.text(
      4,
      5 + i * 2,
      city.padEnd(width - 4),
      i === 2 ? { fg: bg, bg: 0x84e1c2 } : { fg: 0xffffff, bg },
    );
  });
  const x = width + 4;
  ui.text(x, 2, "HAYAMA", { fg: 0xffae84, bg });
  ui.text(x, 5, "Low tide   08:02", { fg: 0xffffff, bg });
  ui.text(x, 7, "High tide  14:33", { fg: 0xffffff, bg });
}

export function columns(ui, width, label) {
  const bg = 0x102831;
  ui.clear(bg);
  ui.text(3, 1, "CELL WIDTH   /   UTF-8", { fg: 0x84e1c2, bg });
  ["Hayama beach", label, "東京 → Osaka", "cafe\u0301"].forEach((name, i) => {
    const y = 4 + i * 3;
    ui.fill(3, y, width, 1, " ", { bg: 0x285460 });
    ui.text(3, y, name, { fg: 0xffffff, bg: 0x285460, maxWidth: width });
    ui.text(32, y, ui.measure(name) + " cells", { fg: 0xffae84, bg });
  });
}
