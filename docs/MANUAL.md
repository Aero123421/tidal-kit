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

## Build your own reader

[Article layout](../tools/manual/article.mjs) converts Markdown tokens to styled UTF-8 ranges with link tags. [Navigation](../tools/manual/reader.mjs) stores a byte offset across resizes. It follows a selected match until the reader scrolls away. [The view](../tools/manual/view.mjs) uses weighted [tracks](ARRANGE.md) and adapts the [key hints](HINTS.md) to the available width. The [document guide](DOCUMENT.md) covers wrapping, hit tests and reflow.
