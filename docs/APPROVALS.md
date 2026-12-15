# Review requests from a streaming assistant

[日本語](APPROVALS.ja.md) · [Session viewer](AGENT-UI.md)

Run the [example](../examples/approvals.mjs) from the repository root with Node.js 20+. The bundled example proposes two calendar label edits. It needs no model, account or network. The reviewer only emits decisions. It never opens paths named in the stream, edits files or executes requests.

```sh
node examples/approvals.mjs > decisions.jsonl
```

Use a fresh output path for each run. The shell truncates an existing file. Interactive mode draws on stderr and requires redirected stdout. To see a plain text frame without making a decision, run `node examples/approvals.mjs --snapshot 100 18`.

<picture>
  <source media="(max-width: 700px)" srcset="approvals-narrow.png">
  <img src="approvals.png" alt="The stream has ended. Request edit-18 still awaits a decision about shortening a Japanese heading.">
</picture>

Press **→** to inspect the second request. Even after **Input ended**, each request needs a separate decision. At 36 × 11 the [request fills the pane](approvals-narrow.png). Press **D** and check the [ID in the confirmation](approvals-confirm.png). **Esc** returns to the request without writing a record.

## Review one request at a time

- **← / →** switch pending requests. New arrivals leave the selected request in place.
- **↑ / ↓** scroll the proposal. **Page Up / Page Down** move a page. Read to the bottom to enable **A** for allow. **D** for deny works at any point.
- Wait for the confirmation prompt, then press **Enter**. **Esc** cancels. Resize or a reported focus change cancels confirmation too.
- **Tab** switches between review and session history. In history, use **/** to search, **Enter** to expand a tool and **End** to resume following. Press **Esc** to leave search before switching back.
- **Q** exits outside search. Pending requests receive no decision.

At 96 columns the session stays beside the request. At 36–95 columns, Tab switches full views. Below 36 × 11 decision keys are disabled.

## Connect a producer

```sh
node examples/approvals.mjs --events examples/approvals/sample.jsonl > from-file.jsonl
cat examples/approvals/sample.jsonl | node examples/approvals.mjs --events - > from-pipe.jsonl
```

A file is read once to EOF. For live updates, replace `cat` with a producer that flushes each line. Interactive pipelines need a Unix controlling terminal at `/dev/tty`. The launcher gives the keyboard to the UI and passes the event stream on descriptor 3. A headless check can read stdin with `--events - --snapshot 40 14`.

Send one UTF-8 JSON object per line, including a final LF. Ordinary [session events](AGENT-UI.md) support `id`, `agent`, `title`, `kind`, `state`, `text` and `delta`. Requests and withdrawals use exactly the fields shown below.

```jsonl
{"id":"msg","agent":"Editor","text":"Checking the heading.","state":"running"}
{"id":"msg","delta":" Two labels need review.","state":"done"}
{"type":"request","id":"en-1","action":"Shorten the heading","text":"- Your next appointment\n+ Next visit"}
{"type":"request","id":"ja-1","action":"Translate the heading","text":"+ 次回の予約"}
{"type":"withdraw","id":"ja-1"}
```

Request IDs are unique per run, 1–24 ASCII letters, digits, dots, underscores or hyphens. They are independent of session IDs. To revise a request, withdraw it and send a new ID. Use nonblank `action` and `text` strings up to 160 and 16,384 UTF-16 code units respectively. LF is permitted. Other control characters, directional controls and Unicode line or paragraph separators are rejected.

The reader stops on malformed input, duplicate IDs, unknown withdrawals, lines over 128 KiB before LF, more than 64 pending requests or more than 4,096 request IDs. Pending requests survive transcript eviction. A withdrawal for a previously decided ID emits nothing.

Confirming **A** for the first request writes one line immediately, even while input is open.

```jsonl
{"id":"en-1","decision":"allow"}
```

A refusal uses `"deny"`. The producer must bind each ID to the exact proposal shown, check it is still pending, consume the decision once and enforce its own permissions. Discard stale or missing decisions. The example keeps no persistent ledger across runs. Exit status 0 means input ended and no requests remain, 2 means the reviewer exited early or left requests pending, and 1 indicates an error. Already written lines remain in the output.

Run `node --test examples/approvals/review.test.mjs` for framing, state and snapshot checks. On Linux, `python3 examples/approvals/terminal_test.py` checks live decisions and terminal restoration with an open pipe.
