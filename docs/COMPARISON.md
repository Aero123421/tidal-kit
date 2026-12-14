# Painting and reading a terminal grid from JavaScript

How much time does a caller spend updating a small status display? How much does reading back the entire grid for a test change that cost?

The [recorded run](../reports/comparison-2.0.0.json) compares Tidal Kit 2.0.0’s JS/Wasm binding with [@opentui/core 0.9.17](https://www.npmjs.com/package/@opentui/core/v/0.9.17) on one Node runtime. Look at `summary` for median and range across trials and `trials` for the underlying measurements. Compare the same workload and mode on each side. A single-row paint touches a small part of the grid, while a snapshot reads all 2,688 cells. For broader workflow choices see [the ecosystem notes](ECOSYSTEM.md).

## Results for this build

The values are median wall-clock microseconds per frame across eight trial means on Linux x86-64, Node 26.15.0. Smaller is faster. All 64 visible grids in each workload matched the independently constructed expected text, including trailing cells.

| 96 × 28 cells | Tidal Kit 2.0.0 JS/Wasm | @opentui/core 0.9.17 |
| --- | ---: | ---: |
| Redraw all visible rows | 32.03 | 107.63 |
| Redraw and read back the grid | 46.60 | 155.44 |
| Replace one row | 0.98 | 4.20 |
| Replace one row and read back the grid | 12.06 | 50.11 |

On this host, the median was lower for Tidal in 4 of the 4 cases. One-row painting varied from 0.70 to 3.26 µs for Tidal and from 3.60 to 5.02 µs for OpenTUI. Background endurance checks were running. This run supports a conclusion about these four JS operations on one machine. For interactive performance, measure the actual app, layout, diff generation, transport and terminal. The comparison package is confined to [bench/compare](../bench/compare/) and is absent from the Tidal runtime.

## Reproduce

Use a trusted checkout, [Node 26.15.0](https://nodejs.org/dist/v26.15.0/) with npm 11.21.3, and a quiet Linux x64 host. The Node version is pinned for both engines. [OpenTUI’s documented Node runtime](https://github.com/anomalyco/opentui/blob/cb9e089dc7df546336f04580886bb3277e4ac7bd/packages/core/README.md) uses experimental FFI. The runner passes that flag to each child. Expect a warning when the native library loads.

From the repository root, install into a temporary directory. The optional comparison uses the npm registry and a platform-specific native library. Tidal’s own build and tests do not require them.

```sh
kit="$PWD"
scratch="$(mktemp -d)"
cp bench/compare/*.mjs bench/compare/package*.json "$scratch/"
cd "$scratch"
npm ci --ignore-scripts --no-audit --no-fund
node run.mjs --check "$kit"
node run.mjs "$kit" > comparison.json
```

The first command after installation checks correctness without publishing timings. The second writes JSON and prints a timing summary on stderr. The runner imports the checkout’s [JavaScript binding](../bindings/js/index.js) and its adjacent `tidal.wasm`. Compare the recorded SHA-256 values before interpreting a rerun. The lockfile pins the native package and transitive dependencies. No terminal or external data source is needed during measurement.

## Equal work

The [fixture](../bench/compare/fixture.mjs) prepares 64 states of a 96 × 28 deployment monitor. Each row has a numeric identifier, a label, a progress bar and a file count. Labels exercise ASCII, Japanese, combining accents, emoji and a joined emoji sequence.

| Workload | Calls per state | What changes |
| --- | --- | --- |
| `scroll` | One clear and 28 line writes | The visible window advances one row |
| `update` | One line write | The last progress bar and count change at fixed width |

Each workload runs twice. **Paint** ends after writing the buffer. **Capture** includes painting and returning the plain grid as a JavaScript string. [The adapters](../bench/compare/trial.mjs) use Tidal’s `clear`, `text`, `snapshot` and [OpenTUI’s public buffer API](https://github.com/anomalyco/opentui/blob/cb9e089dc7df546336f04580886bb3277e4ac7bd/packages/core/src/buffer.ts) with `clear`, `drawText`, `getRealCharBytes(true)` in Unicode width mode. The latter returns UTF-8, so its capture includes decoding and removing one final LF. Both receive the same opaque colors.

A preflight compares **every** frame with a grid built from explicit label widths, retaining all trailing spaces. During warmup and measurement, the harness checks all captured frames and the final grid of each paint pass outside the timer. The report includes the SHA-256 of each preflight sequence with an LF after each frame. Equality covers visible text and spacing for these fixtures. It does not verify styles, all Unicode sequences or physical display.

## Read the measurements

- [The runner](../bench/compare/run.mjs) starts eight pairs of fresh processes sequentially. The first engine alternates and the four cases rotate together within each pair. Each case has six warmup passes and twelve measured passes of 64 frames each. Setup, initial painting, fixture construction and assertions are outside the timer.
- Each trial reports mean elapsed and process CPU microseconds per frame over the measured passes. The summary gives the minimum, median and maximum of those eight trial means for each engine and case. These are batch averages. They cannot predict an individual frame’s worst latency.
- Peak RSS in KiB covers the entire process, including the runtime, module loading, fixtures and all four cases. Process CPU includes background threads. Scheduling, JIT compilation and garbage collection can affect the ranges, especially for one short write.
- The caller selects visible rows in advance. This isolates public JS buffer operations, including Wasm or FFI overhead. The run excludes list indexing, retained scene optimizations, framework bindings, layout, input, terminal diff encoding and I/O. It cannot establish application frame rates or rank native Zig implementations.
