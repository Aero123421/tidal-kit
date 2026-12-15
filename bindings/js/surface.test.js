// Exercise the packed ABI directly. Wrapper checks should never be the only
// thing preventing an old row from being submitted to the host.
import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { codes } from "./input.js";

const binary = await WebAssembly.compile(await readFile(new URL("./tidal.wasm", import.meta.url)));
const key = (code, mods = 0) => [1, codes.indexOf(code), 0, mods, 0, 0];
const press = [2, 0, 0, 0, 2, 2];

async function setup(t) {
  const { exports: core } = await WebAssembly.instantiate(binary);
  const buffer = core.tidal_alloc(256);
  assert.ok(buffer);
  t.after(() => core.tidal_free(buffer, 256));
  function words(values) {
    new Uint32Array(core.memory.buffer, buffer, values.length).set(values);
    return buffer;
  }
  return { core, buffer, words };
}

for (const multiple of [false, true]) {
  test(`Wasm ${multiple ? "multi" : "single"} picker follows its most recent surface`, async t => {
    const { core, buffer, words } = await setup(t);
    const labels = new TextEncoder().encode("Bay\0Peak\0Coast\0");
    new Uint8Array(core.memory.buffer, buffer, labels.length).set(labels);
    const create = multiple ? core.tidal_picker_create_multi : core.tidal_picker_create;
    const picker = create(buffer, labels.length);
    assert.ok(picker);
    t.after(() => core.tidal_picker_destroy(picker));
    const draw = ui => assert.equal(core.tidal_picker_draw(picker, ui, words([0, 0, 36, 6]), 1, 0), 1);
    const event = input => core.tidal_picker_event(picker, words(input));
    const stale = () => {
      assert.equal(core.tidal_picker_confirmation(picker), 6);
      const row = core.tidal_picker_selected(picker);
      assert.equal(event(key("enter")), 0);
      assert.equal(event(press), 0);
      if (multiple) assert.equal(event(key("down", 1)), 0);
      assert.equal(core.tidal_picker_selected(picker), row);
    };
    const a = core.tidal_create(40, 7), b = core.tidal_create(40, 7);
    assert.ok(event(key("enter")) > 0);
    core.tidal_picker_reset(picker);
    draw(a);
    assert.equal(core.tidal_resize(a, 35, 7), 1);
    stale();
    draw(b);
    core.tidal_destroy(a);
    assert.equal(event(press), 1);
    assert.equal(core.tidal_picker_selected(picker), 2);
    assert.ok(event(key("enter")) > 0);
    core.tidal_destroy(b);
    stale();
  });
}

test("Wasm grid rejects stale tickets and rolls back a drag when the surface changes", async t => {
  const { core, buffer, words } = await setup(t);
  const grid = core.tidal_grid_create(5, words([7, 8]), 2, 1);
  assert.ok(grid);
  t.after(() => core.tidal_grid_destroy(grid));
  const frame = buffer + 16, spans = buffer + 128;
  function begin(ui) {
    assert.equal(core.tidal_grid_begin(grid, ui, words([0, 0, 36, 6]), frame, spans, 2), 1);
    return new DataView(core.memory.buffer).getUint32(frame, true);
  }
  const event = input => core.tidal_grid_event(grid, words(input), buffer + 24);
  function state() {
    assert.equal(core.tidal_grid_get_state(grid, buffer), 1);
    const view = new Uint32Array(core.memory.buffer, buffer, 12);
    return { row: view[3], dragging: view[11] };
  }
  const a = core.tidal_create(40, 7), b = core.tidal_create(40, 7);
  assert.equal(core.tidal_grid_commit(grid, begin(a)), 1);
  assert.equal(event(press), 2);
  assert.deepEqual(state(), { row: 1, dragging: 1 });
  assert.equal(core.tidal_resize(a, 30, 7), 1);
  assert.equal(core.tidal_resize(a, 40, 7), 1);
  assert.deepEqual(state(), { row: 0, dragging: 0 });
  assert.equal(core.tidal_grid_cursor_bounds(grid, buffer), 0);
  assert.equal(event(key("enter")), 0);
  const ticket = begin(a);
  core.tidal_destroy(a);
  assert.equal(core.tidal_grid_commit(grid, ticket), 0);
  assert.equal(core.tidal_grid_commit(grid, begin(b)), 1);
  assert.equal(event(key("enter")), 3);
  core.tidal_destroy(b);
  assert.equal(event(press), 0);
  assert.equal(event(key("enter")), 0);
});
