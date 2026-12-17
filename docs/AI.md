# Implement an app with an AI coding assistant

[日本語](AI.ja.md) · [Standalone skill](../skills/tidal-kit/SKILL.md) · [Choose a starter](STARTERS.md) · [Test the result](TEST-SCREEN.md)

Check the SDK the app loads before choosing examples. This guide targets Tidal Kit 2.1.0. The two Zig tests in the skill use the **counter** template. Request it explicitly with `tidal new clicks --language zig --template counter`.

## Give the assistant a local SDK

1. Start with a checkout, an extracted SDK or the dependency in the app. In a generated Zig project, look for `vendor/tidal/skills/tidal-kit/SKILL.md`. For generated C, Rust, Go and Python apps, look for `skills/tidal-kit/SKILL.md` at the app root. With an [existing dependency](DISTRIBUTION.md) or a Node.js project, supply the skill separately.
2. Review `skills/tidal-kit/SKILL.md`. If your tool supports Agent Skills, add the `tidal-kit` folder to your workspace's skill directory. For tools that import an archive, the full SDK contains `dist/skills/tidal-kit.zip`. In a checkout, build that ZIP with `python3 tools/skill_package.py`. It contains the skill, MIT license and project notice. It carries no executable or SDK.
3. For an assistant without skill discovery, give it the path to `SKILL.md` in your prompt. Include the app directory and the SDK location. If you move the skill away from its SDK, give the new SDK path explicitly.
4. Use sample data and run the resulting tests yourself before connecting the app to real systems. A terminal may retain a transcript. Keep secrets and customer data out of test fixtures, examples and shared snapshots.

## Verify the SDK and choose an install method

Use a trusted launcher to [verify a download](RELEASE-INTEGRITY.md) before unpacking. Run `tidal verify FILE --sha256 DIGEST` with an independent trusted digest. For a complete release directory, pass the digest of `SHA256SUMS`. With only the adjacent checksum, `tidal verify FILE` checks consistency.

- **Full SDK.** With Python 3.9+, run `python3 tidal install-cli` from the SDK root (`python tidal install-cli` on Windows). Follow the [PATH instructions](PROJECT-CLI.md) and check `tidal --version` for **Tidal Kit SDK 2.1.0**. With Node.js 20+, `tidal docs --json go TextArea` returns local paths and line numbers. Use `--print` to read the [matching section](MANUAL.md).
- **Existing project.** Run `tidal vendor LANG PROJECT` and review the suggested changes to your manifest. For Rust or Go, add [`--portable`](PORTABLE-DEPS.md) to include all four native targets. Keep the app's existing test command.
- **Registry packages.** Check that the exact version is published before using [Cargo or Go](REGISTRY-NATIVE.md), pip or npm. A locally built package does not establish registry availability. The [npm initializer](../bindings/create-tidal-kit/README.md) targets JavaScript and TypeScript. Use the SDK CLI for the seven-language workflow below.

## Check a generated app

Only run trusted projects. Previews execute app code. With Node.js 20+ and npm, create a file viewer in a fresh directory. Use `tidal new viewer` to choose interactively, or supply the language for scripts.

```sh
tidal doctor js
tidal new viewer --language js
cd viewer
tidal test
tidal inspect --size 44 8 -- README.md
tidal inspect --size 45 8 -- README.md
```

The viewer reads its own README. The second data row starts at `00000004` at 44 columns and `00000008` at 45. Save a reviewed frame for CI and compare it with `--check FILE` before `--`. For a live preview in a terminal try `tidal dev --fit -- README.md`. Each save starts a fresh process.

To test continuity, ask for an addition to `viewer.test.js`. Rerun `tidal test`, or use `node --test viewer.test.js` to run just that file.

> On one TestScreen at 45×8, render, press Down and render again. Resize to 44×8 and back. After each resize render and assert that the selected offset stays `00000008`. The row number should change.

After the tests pass, run `tidal build` for a runnable directory or `tidal package --json` for a ZIP and checksum. If you packaged the viewer, run `tidal verify dist/viewer-node.zip` and compare a relocated preview with the original. Review [runtime requirements and included files](DISTRIBUTION.md) before sharing.

## Requests to try

**A list and preview**

> Share one [design system](DESIGN.md) between the list and preview. Keep the selected row marked when focus moves to the preview. Reserve space for [wrapped buttons](FLOW.md) and give the remaining rows to the list. Use the same [active commands](SHORTCUTS.md) for key handling and footer labels. Press Quit, open Help with F1 and release over Close. Assert that Help stays open and the app keeps running.

**Zig**

> Use the Tidal Kit skill. The 2.1.0 SDK is in ./sdk. Generate ./queue with the Projects template. Replace the sample data with a list of build targets. Two labels should be identical but their IDs should differ. Assert that filtering and moving down chooses the second ID. Keep the selection through a narrow resize. Esc cancels. Include headless tests and the command to run them.

**Rust**

> The extracted SDK is ../sdk. In this crate add a project chooser with a live description. Use the static feature and no additional crates. Keep stable IDs separate from the labels. Test a Japanese paste, cancellation and a one-second idle interval with TestScreen. Keep the SDK unchanged.

**Go**

> Add an opt-in --pick mode to this CLI. Keep the current JSON output byte-for-byte identical without the flag. With the flag, run an inline selector in the controlling terminal and write only the chosen ID to stdout. Test cancellation, empty input and no terminal. Use the SDK at ../sdk, cgo and the tidal_static tag.

**Workers and cancellation**

> Keep the existing Go tool’s noninteractive output. In interactive mode receive job updates on a bounded channel and notify the UI through Options.Wake. Use RunContext, handle cancellation while unfocused, and test completion before the first draw. Keep sorting stable by job ID.

**JavaScript on Node.js**

> Start from the local session example. Stream fixture events into a bounded transcript and link two local PNG files by slot. Searching or scrolling must pause following. Show which record a note belongs to. Test early cancellation and a late image result. Keep everything offline.

**C**

> Adapt the print queue in ./sdk/examples/queue.c. Before cancelling a job, confirm its ID. Test an empty queue, two identical labels, a resize during a click and Escape from the dialog. Write a plain snapshot with no escape sequences.

**Python**

> Use the local tidal wheel to check a list of shipping labels. Show which strings exceed 320 pixels and return those records as JSON in batch mode. Let the user edit a label in the interactive view. Keep the original text when a paste is rejected. Use a local atlas for Japanese glyphs and test without opening a terminal.

**TypeScript**

> Start from the typed color picker in the local SDK. Preview the selected pair in RGB and 256 colors. Keep the name and contrast ratio visible in monochrome. Send only the chosen hex value to stdout. Run strict type checks and drive the same event handlers in TestScreen.

See [worker ownership](WORKERS.md), [the C runner](C.md), [label proof](LABELS.md), [color preview](PALETTE.md), [virtual lists](JOBS.md), [command search](COMMANDS.md), [patch review](DIFF.md) and [agent sessions](AGENT-UI.md) for working examples.

## Check the result

- Run the app’s own tests from a clean directory with the same SDK and toolchain. Inspect what happens when there is no selection and when the workspace path contains spaces.
- Check both the chosen ID and the visible label. A grid comparison alone cannot distinguish records with identical labels.
- For Zig input parsing, split a key sequence across calls to `feed`. Use `timeout` for a lone Esc. Render a frame before sending a click or confirming a new dialog.
- Confirm that an idle step skips drawing. A draw that emits zero bytes is a different result.
- Use an isolated pseudo-terminal for shell integration. Confirm stdout, exit status and terminal restoration on success, Esc and Ctrl+C. A headless test does not exercise the operating system's terminal configuration.

The [documentation test](../tests/documentation.py) compiles and runs the skill examples. See [Zig starters](STARTERS.md), [native SDK installation](INSTALL-NATIVE.md), [deterministic screen tests](TEST-SCREEN.md), and [pipes and inline views](TERMINAL.md).
