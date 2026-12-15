# Edit one JSON profile in a terminal

[日本語](PREFERENCES.ja.md) · [Screen and input](../examples/preferences.zig) · [JSON and options](../examples/preferences_cli.zig) · [Terminal tests](../tests/integration.py)

Use Preferences when a shell command needs a person to check a small record before passing it on. It reads a profile, lets you edit a name and a checkbox, then returns one line of JSON or nothing. It never changes the input file.

Run `zig build preferences` with Zig 0.14.1 in this checkout. The example was added after v2.0.0.

| Edit | Choose Print | Press F1 |
| --- | --- | --- |
| ![Name, daily email digest and the Review shortcut](preferences-en-edit.png) | ![Print highlighted after moving right twice](preferences-en-confirm.png) | ![The confirmation keys replace the dialog](preferences-en-keys.png) |

These captures show the same Kitty window at 24 columns by 6 rows. **Ctrl+S** opens the confirmation with **Back** focused. Press **→** twice to select **Print**. **F1** shows the keys for this dialog. Press **Esc** to return to **Print**, then **Enter** to write the record.

The [example](../examples/preferences.zig) enables `button_hover` on the view. Move the pointer over **Review** while editing a name. The caption gains an underline and typing still goes to the name field. Leave the button to clear the underline. The size and click target stay fixed.

## Use your own data

Build the executables with `zig build apps`. In a shell with a controlling terminal, pass a file with `--from profile.json` or read a pipe with `--from -`.

```sh
printf '%s\n' '{"name":"Ari","daily_digest":false}' |
  zig-out/bin/preferences --from - > reviewed.json
```

Press **Tab** to reach the checkbox, **Space** to enable it, then review and print. The contents of `reviewed.json` will be

```json
{"name":"Ari","daily_digest":true}
```

Cancellation succeeds with empty stdout. The shell still opens the destination before launching a command. Use a separate output file and check that it contains a result before replacing your original.

To check a layout in CI, export the initial screen without opening a terminal.

```sh
zig-out/bin/preferences --ja --snapshot --width 24 --height 6
zig-out/bin/preferences --mono --svg --width 56 --height 12 > profile.svg
```

Exports include the profile name. Use sample data for screenshots.

## Interaction and data rules

- **Name** takes one visible line up to 20 terminal cells. With the name focused, **Ctrl+U** clears it. A question mark is ordinary text. **F1** opens help everywhere.
- **Tab** and **Shift+Tab** move between controls. A mouse click takes effect on release over the same button. If a label disappears when you resize, it stops receiving clicks.
- **Esc** closes one layer at a time. With unsaved edits, choose **Discard** to leave. If you have made no changes, Esc exits immediately.
- Below 24 × 6 the editor pauses. Enlarging the window restores the same draft. Pressing Enter on the resize message has no effect.
- The input must be one UTF-8 JSON object of at most 16 KiB with exactly a string `name` and a boolean `daily_digest`. Missing, duplicate or unknown fields fail before the terminal opens. Diagnostics go to stderr.

## Adapt the example

1. Start with [`Profile.problem`](../examples/preferences.zig). Validate `Field.submission()` when enabling an action. It returns no value during an unfinished paste or after a rejected edit. This prevents a shortcut from silently submitting an older name.
2. Keep one set of full captions in `editing` and `confirming`. [The shortcut bar](HINT_BARS.md) can drop a low-priority action while the guide still spells it out. A disabled key keeps a readable explanation.
3. Give each [dialog](DIALOGS.md) a stable scope ID. Match the input scope to the last frame so a repeated Enter cannot step through a dialog that has yet to appear.
4. Set the result in the event handler. Write it only after `ui.run` returns and the terminal has been restored. The output can then go straight to another command.

Try clearing the name with **Ctrl+U**, moving to the checkbox with **Tab**, then pressing **Ctrl+S** and pasting a new name. The validation handler calls `screen.focusForEvent(ev, .name)` so the paste follows the shortcut even across a [split read](TEST-SCREEN.md#split-a-paste-across-a-focus-change). Use `moveFocusForEvent(ev)` for unmodified arrow keys left to the app. For a background change, use `focus(id)` so that a paste already on its way cannot follow it into another field.

Run `zig build test-apps` for the editor tests. On Linux, `python3 tests/integration.py --prefix zig-out -v -k preferences` also verifies redirected output and terminal restoration.
