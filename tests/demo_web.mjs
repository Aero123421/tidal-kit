// Run after zig build demo-web. tests/showcase.py checks these same references
// against the native executable in CI.
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = name => readFileSync(new URL('../' + name, import.meta.url))
const { instance: { exports: app } } = await WebAssembly.instantiate(read('zig-out/lib/demo.wasm'))
const send = (text, paste = false) => {
  const buf = Buffer.from(text)
  new Uint8Array(app.memory.buffer, app.input(), buf.length).set(buf)
  return app.send(buf.length, Number(paste))
}
const snapshot = () => {
  const n = app.svg()
  assert(n > 0)
  return Buffer.from(app.memory.buffer, app.svgptr(), n)
}
for (const [name, page, cols, rows] of [
  ['horizon', 1, 100, 30], ['horizon-narrow', 1, 60, 24],
  ['orbit', 2, 100, 30], ['type', 3, 100, 30],
]) {
  app.start(cols, rows, 0)
  send(' ' + page) // Pause at the reference time of 2.00 s.
  assert(app.tick(0) > 0)
  assert(snapshot().equals(read('docs/' + name + '.svg')), name + ' differs from its native frame')
  assert.equal(app.tick(1000), 0)
  console.log('Matched', name + '.svg')
}

// In Type a rejected paste must be distinguishable from an accepted one so
// the host can keep the proposed text available for editing.
assert.equal(send('a'.repeat(500), true), 0)
send('\x15')
assert.equal(send('a'.repeat(509) + '海', true), 1)
assert.equal(send('x', true), 0)
app.size(36, 12)
assert(app.tick(0) > 0)
assert.match(snapshot().toString(), /U\+6D77/)
send('\x03')
assert(app.state() & 8)
console.log('PASS Type input limit, resize and exit')
