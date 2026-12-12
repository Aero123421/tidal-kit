// Run with Node.js 20+. This is the same JSX model expressed with createElement.
import { createElement as h, useState } from "react";
import {
  App, Attr, Box, Progress, Row, Spacer, Spinner, Text, VirtualList,
  useApp, useInput, useSize,
} from "tidal-kit-react";

const count = 1_000_000;
const sky = 0x7ededf, peach = 0xffa789, lilac = 0xb89afd;
const muted = 0x9baaca, bg = 0x0b0e18, edge = 0x323e59, white = 0xe9effb;
const names = ["Citrine", "Harbor", "Orion", "Tempest", "Mirage", "Faraday", "Atoll", "Solstice"];
function RecordExplorer() {
  const { width, height } = useSize();
  const { stop } = useApp();
  const [selected, select] = useState(528623);
  const [motion, setMotion] = useState(true);
  const rows = Math.max(1, height - 11);
  const start = Math.min(count - rows, Math.max(0, selected - Math.floor(rows / 2)));
  function move(by) { select(n => Math.min(count - 1, Math.max(0, n + by))); }
  useInput(e => {
    if (e.type === "key") {
      if (e.code === "escape" || e.text === "q") stop();
      if (e.text === " ") setMotion(n => !n);
      if (e.code === "up" || e.text === "k") move(-1);
      if (e.code === "down" || e.text === "j") move(1);
      if (e.code === "page_up") move(-rows);
      if (e.code === "page_down") move(rows);
      if (e.code === "home") select(0);
      if (e.code === "end") select(count - 1);
    }
    if (e.type === "mouse" && e.kind === "press") {
      if (e.button === "wheel_up") move(-3);
      if (e.button === "wheel_down") move(3);
      if (e.button === "left" && e.y >= 6 && e.y < 6 + rows && e.x >= 4 && e.x < width - 4)
        select(start + e.y - 6);
    }
  });
  if (width < 48 || height < 14) return h(Text, { fg: sky }, "Tidal Kit  /  48 × 14 minimum    q  quit");

  function record(i) {
    const active = i === selected;
    const channel = i % 3;
    const color = [sky, lilac, peach][channel];
    const depth = 0.15 + 0.85 * Math.abs(Math.sin(i * 3.7));
    return h(Row, { gap: 2, bg: active ? 0x24354d : bg, fg: active ? white : muted },
      h(Text, { width: 2, fg: sky }, active ? "›" : ""),
      h(Text, { width: 8 }, String(i + 1).padStart(7, "0")),
      h(Text, { width: 10, fg: color }, names[i % names.length]),
      width >= 68 && h(Text, { width: 9 }, ["DESK", "TABLET", "MOBILE"][channel]),
      h(Progress, { value: depth, flex: 1, fg: active ? color : 0x455578, bg: 0x1e273c }),
      h(Text, { width: 5, align: "right" }, Math.floor(100 * depth), "%"),
    );
  }
  return h(Box, { paddingX: 3, paddingY: 1, gap: 1, bg, border: edge },
    h(Row, { height: 1, gap: 1 },
      h(Spinner, { variant: "wave", active: motion, fg: sky }),
      h(Text, { attrs: Attr.bold, fg: white }, "TIDAL / React"),
      h(Spacer),
      h(Text, { fg: muted }, "1,000,000 records"),
    ),
    h(Row, { height: 1 },
      h(Text, { fg: sky }, "Sample index"),
      h(Spacer),
      h(Text, { fg: muted }, rows, " rows in view"),
    ),
    h(VirtualList, { itemCount: count, start, rows, renderItem: record }),
    h(Progress, { value: (selected + 1) / count, fg: sky, bg: edge }),
    h(Text, { fg: muted }, width >= 76
      ? "↑ ↓  select    PgUp PgDn  page    Home End  jump    space  motion    q  quit"
      : "↑ ↓  select   Home End  jump   q  quit"),
  );
}
await App.render(h(RecordExplorer), { mouse: true });
