import { basename } from "node:path";
import { runApp } from "tidal-kit";
import { ImageDeck } from "tidal-kit/attachments";
import { readPNG } from "./sources.js";
import { createReview } from "./review.js";
import { isMain, previewArgs } from "./starter-preview.js";

if (isMain(import.meta)) await start();

async function start() {
  const { args: paths, preview, width, height } = previewArgs(process.argv.slice(2), 112, 22, { files: true });
  if (paths.length > 8) throw new Error("Choose up to eight screenshots");
  const deck = await ImageDeck.create({ allowTall: true, maxEntries: 8 });
  try {
    // Replace onNote to send the observation to your own application.
    const notes = [];
    const review = createReview({ deck, onNote(note) {
      if (notes.length === 512) notes.shift();
      notes.push(note);
    } });
    review.log.push({ agent: "Review", text: "Use : to add notes, / to search and q to finish.\n" +
      "The last 512 notes will be printed as JSON lines after you exit." });
    for (const [i, path] of paths.entries()) {
      await review.addCapture(i + 1, basename(path), await readPNG(path));
    }
    if (preview) {
      const { TestScreen } = await import("tidal-kit/testing");
      const screen = await TestScreen.create({ ...review.app, width, height });
      try { process.stdout.write((await screen.render()).text); }
      finally { await screen.close(); }
    } else await runApp(review.app);
    for (const note of notes) console.log(JSON.stringify(note));
  } finally {
    await deck.destroy();
  }
}
