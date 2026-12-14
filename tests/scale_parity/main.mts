import { Tidal } from "tidal-kit";

export async function run(wasm = new Uint8Array()) {
  const ui = await Tidal.create(1, 1, wasm);
  const x = ui.scale(1750000000, 1750000100, 0, 600);
  const y = ui.scale(1, 10000, 80, 0, "log");
  const positions = y.projectMany([0, 1, 10, 100, 1000, 10000, 10001, NaN]);
  const rows = [
    [x.project(1750000001), x.project(1750000010), x.invert(60)],
    [...positions],
    [...y.invertMany(positions)],
    [...ui.scale(100, 1, 0, 100, "log").ticks(7)],
  ];
  ui.destroy();
  return rows.map(row => row.map(n => (n === null || Number.isNaN(n)) ? -1 : Math.round(n)).join(","));
}
