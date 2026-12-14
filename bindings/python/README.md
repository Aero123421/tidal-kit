# Tidal Kit for Python

[Pick a color from a PNG](../../docs/VIEWPORT.md) · [Check localized labels and export a PNG](../../docs/LABELS.md)

Draw a terminal grid, capture plain text for tests, or send ANSI updates through your own output loop. The `tidal` module uses standard-library `ctypes`. Use `App` for a native terminal loop or `Tidal` for a grid with no terminal I/O.

- **Start** · [Generate an app](#generate-a-local-app) · [Install offline](#install-offline) · [Add a picker to a script](#pick-one-or-more-rows-in-a-script)
- **Run and test** · [Show progress](#show-progress-on-stderr) · [Handle input](#run-an-interactive-app) · [Use asyncio](#use-an-asyncio-data-source) · [Test without a terminal](#test-the-same-callbacks-without-a-terminal)
- **Build a view** · [Edit text](#edit-unicode-text) · [Filter records](#filter-records-and-compose-a-draft) · [Lay out panes](#keep-the-main-pane-visible-on-resize) · [Route focus](#route-focus-and-modal-input)
- **Draw** · [Show images](#draw-images-alongside-text) · [Plot measurements](#plot-irregular-measurements) · [Draw paths](#draw-and-hit-test-reusable-paths)

## Generate a local app

From the extracted full SDK root, use 64-bit Python 3.9+ with `ctypes`. On Windows x64 use `python` in place of `python3`. Choose a new directory. The test and snapshot run without a terminal or pip install.

```sh
python3 tools/doctor.py python --template snippets
python3 tools/new.py python my-notes --template snippets
cd my-notes
python3 -m unittest test_snippets
python3 snippets.py --snapshot
```

Run `python3 snippets.py` in a terminal. Type `meeting`, press Enter to insert the notes and edit the draft. Ctrl+S prints the text after the terminal closes. Esc cancels. The app prints a preview when redirected. To edit and pipe the result, use `python3 snippets.py -i > draft.txt` with an attached terminal.

Keep the local `tidal/` package beside the script. It includes both shared libraries for one target and the notices. From the SDK root, `python3 tools/new.py python my-counter` generates the smaller Enter/click counter and `test_counter.py`.

### Add Tidal to an existing app

Run `python3 tools/new.py python my-deps --library` from the SDK root. Copy the entire `my-deps/tidal/` folder so `from tidal import Tidal` works with your launch command.

| How you run the app | Where to put `tidal/` |
| --- | --- |
| `python3 report.py` | Beside `report.py` |
| `python3 -m invoice` from a project root containing `invoice/__main__.py` | In the project root, beside `invoice/` |

For an installed console script, [install the matching wheel](#install-offline) in the same environment as the command.

#