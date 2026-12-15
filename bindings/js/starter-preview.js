import { realpathSync } from "node:fs";
import { fileURLToPath } from "node:url";

// Older Node releases lack import.meta.main. Resolve symlinked launchers,
// and allow imports from stdin or eval without a file-backed entry point.
export function isMain(meta) {
  if (typeof meta.main === "boolean") return meta.main;
  if (!process.argv[1]) return false;
  try { return realpathSync(process.argv[1]) === realpathSync(fileURLToPath(meta.url)); }
  catch { return false; }
}

// Parse --preview [WIDTH HEIGHT] without changing the caller's arguments.
// A bare flag keeps the app's usual size. Use ./123 for a numeric filename.
export function previewArgs(argv, width, height, { files = false } = {}) {
  const args = argv.slice();
  const at = args.indexOf("--preview");
  const stop = args.indexOf("--");
  if (at < 0 || (stop >= 0 && stop < at)) return { args, width, height, preview: false };

  args.splice(at, 1);
  const w = args[at], h = args[at + 1];
  const dimension = /^[1-9]\d{0,2}$/;
  const usage = "Use --preview [WIDTH HEIGHT] with 1..256 columns and 1..128 rows";
  if (dimension.test(w) && dimension.test(h)) {
    width = Number(w);
    height = Number(h);
    if (width > 256 || height > 128) throw new Error(usage);
    args.splice(at, 2);
  } else if (/^[+-]?\d+$/.test(w) || (dimension.test(h) && !w.startsWith("--"))) {
    throw new Error(usage);
  }
  if (!files && args.length) throw new Error(usage);
  return { args, width, height, preview: true };
}
