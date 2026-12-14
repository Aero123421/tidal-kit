// Edit this palette or replace it with your own records.
import { column, Focus, row, text, view, Viewport, virtualList,
  type AppOptions, type Color, type ThemePreset } from "tidal-kit";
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

export function createPicker(choose: (value: string) => void, preset: ThemePreset = "harbor"): AppOptions {
  const focus = new Focus();
  const filter = new LineEditor({ maxBytes: 128 });
  const list = new Viewport();
  let matches = palette;
  let visible = false;
  function refresh() {
    const query = filter.value.trim().toLowerCase();
    matches = palette.filter(item => item.name.toLowerCase().includes(query));
    list.fit(matches.length, list.rows);
    list.select(0);
  }

  return {
    mouse: true, focusedInput: true,
    draw(ui) {
      const system = ui.designSystem({ theme: ui.themePreset(preset) });
      const width = Math.min(ui.width, 40);
      const height = Math.min(ui.height, Math.max(1, palette.length) + 3);
      visible = width >= 24 && height >= 4;
      if (!visible) {
        ui.draw(text("Esc Cancel  24×4 min"), { focus, system });
        return;
      }
      const count = filter.canSubmit ? matches.length : 0;
      const position = count ? list.selected + 1 : 0;
      const colors = virtualList({ id: "colors", pointer: true, count, viewport: list }, (index, active) => {
        const item = matches[index]!;
        return row(system.style("row", { selected: active, focused: true }),
          text(active ? "› " : "  ", { fg: system.theme.accent }),
          view((screen, bounds) => screen.region(bounds).clear(item.color), { width: 3 }),
          text(" " + item.name, { flex: 1 }),
          text(" " + hex(item.color)));
      });
      const empty = filter.canSubmit
        ? text("No matching colors", { flex: 1, part: "secondary" })
        : text("! Input rejected", { flex: 1, part: "warning" });
      const hints = count ? [
        { key: "Enter", label: "Pick", priority: 1 },
        { key: "↑↓", label: "Move" },
      ] : [];
      hints.push({ key: "Esc", label: "Cancel", priority: 2 });
      const panel = column({ width, height },
        row({ height: 1 },
          text("Pick a color", { part: "title", flex: 1 }),
          text(filter.canSubmit ? position + "/" + count : "", { part: "secondary" })),
        row({ height: 1 }, text("Filter  ", { part: "secondary" }),
          view(filter, { id: "filter", flex: 1, onEdit: refresh })),
        count ? colors : empty,
        row({ height: 1 },
          text(count ? "" : "Edit filter", { part: "secondary" }),
          view((screen, area) => screen.region(area).hintBar(hints, {
            theme: system.theme, trailing: hints.length - 1, keepGap: true,
          }), { flex: 1 })));
      ui.draw(column({ justify: "center", alignItems: "center" }, panel), { focus, system });
    },
    onEvent(event, { stop }) {
      if (event.type === "key" && event.code === "escape" && !event.alt && !event.ctrl) return stop();
      if (!visible || focus.dispatch(event) || !filter.canSubmit || !matches.length) return;
      const i = list.activationIndex;
      const item = i === null ? undefined : matches[i];
      if (event.type === "key" && event.code === "enter" && item && !event.alt && !event.ctrl && !event.shift) {
        choose(hex(item.color));
        stop();
      } else if (event.type === "key") list.handle(event);
    },
  };
}
