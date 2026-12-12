import { test } from "node:test";
import assert from "node:assert/strict";
import { TestScreen } from "tidal-kit/testing";
import { ImageDeck } from "tidal-kit/attachments";
import { createReview } from "./review.js";

test("adding a note keeps the original image and emits its SHA-256", async () => {
  const deck = await ImageDeck.create({ mode: "cells" });
  const notes = [];
  const review = createReview({ deck, onNote: note => notes.push(note) });
  const screen = await TestScreen.create({ ...review.app, width: 112, height: 22 });
  try {
    const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAIAAAABCAYAAAD0In+KAAAAEUlEQVR4nGPgFlP8z8nJyQAABw0BXVapxQQAAAAASUVORK5CYII=", "base64");
    await review.addCapture(1, "desktop.png", png);
    assert.match((await screen.render()).text, /desktop\.png/);
    screen.press(":");
    screen.paste("位置を確認");
    screen.press("q");
    screen.press("enter");
    assert.equal(screen.stopped, false);
    const frame = await screen.render();
    assert.match(frame.rows[0], /1 note/);
    assert.match(frame.text, /位置を確認q/);
    assert.equal(review.log.at(-1).imageKey, review.log.at(0).imageKey);
    assert.match(notes[0].sha256, /^[0-9a-f]{64}$/);
    assert.equal((await screen.render()).ansi.length, 0);
    screen.resize(50, 16);
    assert.match((await screen.render()).text, /位置を確認q/);
    screen.press("q");
    assert.equal(screen.stopped, true);
  } finally {
    await screen.close();
    await deck.destroy();
  }
});
