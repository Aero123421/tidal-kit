# Search the SDK offline

[日本語](MANUAL.ja.md) · [Source](../tools/help.mjs) · [Reader tests](../tests/manual.test.mjs) · [Terminal checks](../tests/manual_pty.py)

Find a function, try a guide or send one section to an editor. Use Node.js 20 or later from a checkout or an extracted full SDK. The command reads the Markdown next to it, including local edits. There is no install step or index to update.

```sh
node tools/help.mjs python pick_many
```

<picture>
  <source media="(max-width: 700px)" srcset="manual-narrow.png">
  <img src="manual.png" alt="The SDK manual highlights pick_many in a Python example. On wider screens, English and Japanese search results appear beside the code.">
</picture>

Type `/` to replace the query. For example, try `zig scatter`, `go TextArea` or `ja 折り返し`. All words must match. Language names narrow the search to guides and sections for that host. `en` and `ja` select the language of the documentation, inferred for files without a language suffix. The search ignores case and normalizes width. A heading, path or guide name can match even when the term is absent from the displayed paragraph.

| To… | Use |
| --- | --- |
| Choose a section | ↑ and ↓, or click the result. Enter finishes a search. Esc cancels an edit. |
| Read | PgUp, PgDn, j, k, Home, End or the wheel |
| Find a term in the displayed text | n and N move between occurrences of the longest matching query word. |
| Follow a local guide | Tab or Shift+Tab, then Enter. A click opens it directly. ← goes back. |
| Return the section | p writes Markdown to stdout after the terminal is restored. |
| Leave without a result | q while reading |

Below 72 columns, the list and article take turns. The reader needs at least 28 columns and 7 rows. At smaller sizes it holds your place until you enlarge the terminal. Only links to indexed local sections open. The display simplifies Markdown and wraps long code lines. Use the exported section to copy a code sample with its original line breaks.

## Compose with other commands

```sh
node tools/help.mjs --list rust clipboard
node tools/help.mjs --json go TextArea
node tools/help.mjs --print python pick_many
node tools/help.mjs --pick zig scatter | wc -l
node tools/help.mjs --snapshot 42 12 python pick_many
```

- Without a terminal on stdin and stdout, the default is `--list`. Each row contains `path:line`, a tab and the heading. `--json` yields `file`, `line` (one-based), `title` and `lang`.
- `--print` returns the best section from its heading to just before the next heading, with LF line endings and terminal controls removed. For a term beginning with a dash use `--print -- --wrap`.
- `--pick` uses the terminal on stdin and stderr. Its stdout stays empty until you choose `p`. The example counts lines in the chosen section.
- `--snapshot` draws a plain text frame of a given size, including in CI.
- A noninteractive search with `--list`, `--json` or `--print` exits with 1 on no matches. Usage errors exit with 2. Keep the query to one line of at most 512 UTF-8 bytes.

In this checkout, search for a guide by filename without the extension, or use spaces between the words. Try `ja readable labels` or `en js flow`. The latter opens the JavaScript API table. For a command, keep its words in order. The reader favors a single example containing them, so `./tidal inspect --check` can skip the project name. Keep `./` to distinguish the checkout launcher from the npm command.

```sh
node tools/help.mjs --print en ./tidal inspect --check
node tools/help.mjs --list ja ./tidal dev --fit
```

In this checkout, pass a result's location as the entire query to reopen it. For example, print the second result for Go, then open a section by its Markdown link. These lookups are newer than the v2.0.0 SDK.

```sh
ref=$(node tools/help.mjs --list go TextArea | sed -n '2p' | cut -f1)
test -n "$ref" && node tools/help.mjs --print "$ref"
node tools/help.mjs --print 'docs/DOCTOR.md#fix-a-blocked-result'
```

For JSON results, join `file` and `line` with `:`. In the reader, press `/`, paste the location and press Enter. Keep the path's original case. Only indexed sections open. A line number must point to the heading itself. If an edit moved it, run `--list` again.

## Build your own reader

[Article layout](../tools/manual/article.mjs) converts Markdown tokens to styled UTF-8 ranges with link tags. [Navigation](../tools/manual/reader.mjs) stores a byte offset across resizes. It follows a selected match until the reader scrolls away. [The view](../tools/manual/view.mjs) uses weighted [tracks](ARRANGE.md) and adapts the [key hints](HINTS.md) to the available width. The [document guide](DOCUMENT.md) covers wrapping, hit tests and reflow.

## Read the guide in a browser

Download the [standalone HTML guide](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0-Guide.html) and open it with JavaScript enabled. It includes the release's articles, examples, screenshots and reference files. Press **/** or **Ctrl/⌘ K** to search. Type `python pick_many` or `折り返し`, then use the arrow keys and Enter. Escape closes search. The language switch opens a translation where available. The terminal manual reads your current checkout, so it also finds edits made after the release.

Choose **Terminal gallery** to compare screenshots at different widths and color depths. Click an image to open it and click again to see its original size. **Download** saves a copy of the current file. The gallery also links to four interactive HTML demos that run separately. External links marked ↗ leave the guide.

The **source edition** also links each capture to its guide and implementation. Open **Files → Layout** to see which label fell four cells short, then choose **Source** to inspect the layout recorder. In **Sheet → Full cell**, **Guide** opens the section about finding a note. Browser Back restores your choice. Copy the address fragment to open the same view and language in another copy of this guide.

To rebuild the guide from a trusted checkout, install Pandoc on your PATH and lxml in your Python environment. The reference build uses Pandoc 3.1.11.1, Python 3.12 and lxml 6.1.1. Run from the root of a Git checkout with the changes committed.

```sh
git archive --format=tar.gz --prefix=tidal-kit/ -o source.tar.gz HEAD
python3 -I tools/guide/build.py source.tar.gz Guide.html --checkout
```

`--checkout` shows the archived commit in the header. The published v2.0.0 HTML predates Files, Preferences and search in Sheet. Uncommitted edits stay out of the archive.

The [generator](../tools/guide/build.py) checks local references and converts Markdown with Pandoc. To run the optional [offline browser test](../tools/guide/check.py), install Playwright and Chromium, then run `python3 -I tools/guide/check.py Guide.html`. Set `CHROMIUM` to use an existing Chromium executable. Set `TIDAL_IN_MEMORY=1` to test the contents in environments without local file navigation.
