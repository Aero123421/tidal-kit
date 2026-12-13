// The caller owns scrolling. Each entry represents a line of deployment output.
// Keep the widths explicit so neither implementation gets to define the oracle.
export const columns = 96, rows = 28, frameCount = 64;
const labels = [
  ["東京", 4], ["cafe\u0301", 4], ["開発", 4], ["🚀", 2],
  ["👩‍💻", 2], ["大阪", 4], ["test", 4], ["eu", 2],
];

function line(id, tick) {
  const [label, cells] = labels[id % labels.length];
  const prefix = String(id).padStart(6, "0") + "  ";
  const step = tick % 40;
  const suffix = "  sync  [" + "#".repeat(step) + ".".repeat(40 - step) +
    "]  " + String(tick).padStart(4, "0") + " files";
  const text = prefix + label + suffix;
  const expected = text + " ".repeat(columns - prefix.length - cells - suffix.length);
  return { text, expected };
}

export function fixture(kind) {
  const base = Array.from({length: rows}, (_, y) => line(y, y));
  const frames = Array.from({length: frameCount}, (_, i) => {
    const grid = base.slice();
    if (kind === "scroll") {
      for (let y = 0; y < rows; y++) grid[y] = line(i + y + 1, i + y + 1);
    } else {
      // Replace a fixed-width field. The untouched rows must survive.
      grid[rows - 1] = line(rows - 1, rows + i);
    }
    return {
      lines: grid.map(row => row.text),
      expected: grid.map(row => row.expected).join("\n"),
    };
  });
  return { base: base.map(row => row.text), frames };
}
