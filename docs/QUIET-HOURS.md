# Pick a daily interval from a terminal

[日本語](QUIET-HOURS.ja.md) · [CLI](../examples/quiet-hours.mjs) · [Dial](../examples/quiet-hours/dial.mjs) · [Tests](../tests/quiet-hours.test.mjs)

Choose when an app should pause notifications. The picker prints a pair of wall-clock times. Your app decides the time zone, handles daylight saving transitions and applies the schedule. Trying the example leaves system settings alone.

Run this from a checkout or an extracted full SDK with Node.js 20 or later. The two Wasm modules are included.

```sh
node examples/quiet-hours.mjs
```

![A 24-hour clock. The selected arc runs from 22:30 past midnight to 07:15. The pause lasts 8 hours and 45 minutes.](quiet-hours.png)

Drag a handle or click the ring to move the nearer end. **Tab** switches fields. **← →** move by five minutes, **Shift+← →** by one minute and **↑ ↓** by an hour. Type `2315` to set 23:15, or paste `23:15-06:40` to replace both times. **Space** selects the complementary interval. **r** restores the starting values.

**Enter** prints one JSON line after the terminal is restored. **Esc** cancels a drag or an unfinished edit first. With no edit in progress, **Esc** exits silently. **q** and **Ctrl+C** quit directly.

## Use the selection

The example below reads the result in a second process. Keep stdin and stderr connected to your terminal. Redirecting stdout selects the cell interface on stderr in auto mode.

```sh
node examples/quiet-hours.mjs --start 23:15 --end 06:40 |
  node --input-type=module -e '
    let text = "";
    for await (const chunk of process.stdin) text += chunk;
    if (text) console.log(JSON.parse(text).durationMinutes);
  '
```

Press **Enter** without editing to print `445`. Cancel to print nothing. A positive interval shorter than 24 hours has one unambiguous representation. An end before the start belongs to the following day. Equal times, incomplete edits and invalid pastes block confirmation.

With the original defaults, the picker returns

```json
{"start":"22:30","end":"07:15","durationMinutes":525,"overnight":true}
```

## Try the same controls at another size

[Character cells](quiet-hours-cells.png) keep four clock labels as text. In a [narrow window](quiet-hours-narrow.png) the large digits give way to the exact times in the two fields. `NO_COLOR=1` omits the artwork and keeps the focus marker. At less than 18 columns or 5 rows the picker refuses confirmation until the interval fits again.

```sh
node examples/quiet-hours.mjs --images=cells
node examples/quiet-hours.mjs --snapshot 18 5
node examples/quiet-hours.mjs --svg 96 24 > wide.svg
node examples/quiet-hours.mjs --svg 18 5 > compact.svg
node --test tests/quiet-hours.test.mjs
```

Compare the exported [96 × 24 dial](quiet-hours.svg) and [18 × 5 form](quiet-hours-compact.svg). Both images come from the same draw function. The test regenerates both files in memory and compares every byte. [Save a frame in your language](SNAPSHOTS.md).

For [xterm with SIXEL](quiet-hours-sixel.png), pass `--images=sixel:12x24` only if your terminal supports SIXEL and its cells measure 12 by 24 pixels. See [capture settings](TERMINAL-CAPTURES.md) for the tested configurations.

## Reuse the interaction

- [The dial](../examples/quiet-hours/dial.mjs) caches the markings on a separate pixel surface. A [sweep gradient](PAINTS.md) starts halfway around the *unselected* arc so the join never crosses the selected interval. `paneMap` maps either a mouse cell or a measured pixel to the same clock angle.
- [The view](../examples/quiet-hours/view.mjs) uses [tracks](ARRANGE.md) to make the dial optional. Adjacent background cells form the large digits without depending on block glyph metrics. [Keyboard hints](HINTS.md) supply their own hit spans.
- [The controller](../examples/quiet-hours/picker.mjs) keeps a copy of the times until a [gesture](GESTURES.md) finishes. Losing focus or resizing rolls the preview back. The [terminal test](../tests/quiet_hours.py) checks output separation, cancellation and restoration.
