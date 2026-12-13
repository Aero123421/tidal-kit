// Edit this palette or replace it with your own records.
import { Attr, column, Focus, row, text, view, Viewport, virtualList,
  type AppOptions, type Color } from "tidal-kit";
import { LineEditor } from "tidal-kit/line-editor";

type Swatch = { name: string; color: Color };
const palette: Swatch[] = [
  { name: "Lagoon", color: 0x51e3c2 },
  { name: "Deep blue", color: 0x709aff },
  { name: "Ice blue", color: 0x96e4ff },
  { name: "Coral", color: 0xff8866 },
  { name: "Honey", color: 0xffcd68 },
  { name: "Iris", color: 0xc0a1ff },
];
const hex = (color: Color) => "#" + color.toString(16).padStart(6, "0");

export function createPicker(choose: (value: string) => void): AppOptions {
  const focus = new Focus();
  const filter = new LineEditor({ maxBytes: 128 });
  const list = new Viewport();
  let matches = palette;
  let painted = matches, stalePress = false;
  let visible = false;

  return {
    mouse: true, focus: true,
    draw(ui) {
      visible = ui.width >= 24 && ui.height >= 4;
      if (!visible) {
        ui.draw(text("24 × 4 minimum   Esc quit"), { focus });
        return;
      }
      const colors = virtualList({ count: matches.length, viewport: list }, (index, active) => {
        const item = matches[index]!;
        return row({ bg: active ? 0x23314a : 0x0b0e18 },
          text(active ? "› " : "  "),
          view((screen, bounds) => screen.region(bounds).clear(item.color), { width: 3 }),
          text(" " + item.name, { flex: 1 }),
          text(hex(item.color), { fg: item.color }));
      });
      ui.draw(column({},
        text("PICK A COLOR", { attrs: Attr.bold, fg: 0x51e3c2 }),
        row({ height: 1 }, text("Filter  "), view(filter, { id: "filter", flex: 1 })),
        !filter.canSubmit ? text("Input rejected · edit filter", { flex: 1 }) :
          matches.length ? colors : text("No matching colors", { flex: 1 }),
        text("↑↓ move  Enter pick  Esc", { fg: 0x91a1bf }),
      ), { focus });
      painted = matches;
      stalePress = false;
    },
    onEvent(event, { stop }) {
      if (event.type === "key" && event.code === "escape") return stop();
      if (!visible) return;
      // A press on the old rows must not confirm the new first result.
      if (event.type === "mouse" && event.kind === "press" && event.button === "left" &&
          matches !== painted && event.y >= 2 && event.y < 2 + Math.min(list.rows, painted.length))
        stalePress = true;
      const before = filter.value;
      if (focus.dispatch(event)) {
        if (filter.value !== before) {
          const query = filter.value.trim().toLowerCase();
          matches = palette.filter(item => item.name.toLowerCase().includes(query));
          list.fit(matches.length, list.rows);
          list.select(0);
        }
        return;
      }
      const item = matches[list.selected];
      if (event.type === "key" && event.code === "enter" && item && filter.canSubmit && !stalePress) {
        choose(hex(item.color));
        stop();
      } else list.handle(event);
    },
  };
}
