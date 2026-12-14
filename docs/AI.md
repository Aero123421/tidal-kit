# Implement an app with an AI coding assistant

The [Tidal Kit skill](../skills/tidal-kit/SKILL.md) teaches a coding assistant how to find the local SDK, choose terminal ownership, wire real input to an application and verify it without a real terminal. It includes two runnable Zig tests and recipes for Rust, Go and JavaScript. It targets Tidal Kit 2.0.0.

## Give the assistant a local SDK

1. Start with a checkout or an extracted SDK. Use the full SDK to generate a Rust or Go app. For an existing CLI with a [standalone binding](INSTALL-NATIVE.md#choose-a-package), give the assistant its directory and the skill separately. The smaller Zig archive contains the Zig library, examples, starters and the same skill. In a generated Zig project the skill is available at `vendor/tidal/skills/tidal-kit/SKILL.md`. The [Rust and Go generator](INSTALL-NATIVE.md) puts it at `skills/tidal-kit/SKILL.md` next to a local `sdk/`.
2. Review `skills/tidal-kit/SKILL.md`. If your tool supports Agent Skills, add the `tidal-kit` folder to your workspace's skill directory. For tools that import an archive, the full SDK contains `dist/skills/tidal-kit.zip`. In a checkout, build that ZIP with `python3 tools/skill_package.py`. It contains the skill, MIT license and project notice. It carries no executable or SDK.
3. For an assistant without skill discovery, give it the path to `SKILL.md` in your prompt. Include the app directory and the SDK location. If you move the skill away from its SDK, give the new SDK path explicitly.
4. Use sample data and run the resulting tests yourself before connecting the app to real systems. A terminal may retain a transcript. Keep secrets and customer data out of test fixtures, examples and shared snapshots.

With Node.js 20+ in the SDK root, use `node tools/help.mjs --json go TextArea` to get local source paths and heading line numbers. Use `--print` for the matching Markdown. Consult the [offline manual](MANUAL.md) for search filters and exit codes.

## Pick a starting point

Use [the toolchain check](DOCTOR.md) from the full SDK. For an existing Rust or Go app, the [local library generator](INSTALL-NATIVE.md#add-tidal-to-an-existing-cli) creates a dependency without editing your manifest. The library-only output has no sample app or skill. For a new Zig, Rust or Go app, choose `counter`, `projects`, `jobs` or `compose`. Pick the closest interaction first and make the starter tests pass before replacing the data. The [documentation map](README.md) covers each host’s feature set.

## Requests to try

**Zig**

> Use the Tidal Kit skill. The 2.0 SDK is in ./sdk. Generate ./queue with the Projects template. Replace the sample data with a list of build targets. Two labels should be identical but their IDs should differ. Assert that filtering and moving down chooses the second ID. Keep the selection through a narrow resize. Esc cancels. Include headless tests and the command to run them.

**Rust**

> The extracted SDK is ../sdk. In this crate add a project chooser with a live description. Use the static feature and no additional crates. Keep stable IDs separate from the labels. Test a Japanese paste, cancellation and a one-second idle interval with TestScreen. Keep the SDK unchanged.

**Go**

> Add an opt-in --pick mode to this CLI. Keep the current JSON output byte-for-byte identical without the flag. With the flag, run an inline selector in the controlling terminal and write only the chosen ID to stdout. Test cancellation, empty input and no terminal. Use the SDK at ../sdk, cgo and the tidal_static tag.

**Workers and cancellation**

> Keep the existing Go tool’s noninteractive output. In interactive mode receive job updates on a bounded channel and notify the UI through Options.Wake. Use RunContext, handle cancellation while unfocused, and test completion before the first draw. Keep sorting stable by job ID.

**Node.js**

> Start from the local session example. Stream fixture events into a bounded transcript and link two local PNG files by slot. Searching or scrolling must pause following. Show which record a note belongs to. Test early cancellation and a late image result. Keep everything offline.

See [worker ownership](WORKERS.md), [virtual lists](JOBS.md), [command search](COMMANDS.md), [patch review](DIFF.md) and [agent sessions](AGENT-UI.md) for working examples.

## Check the result

- Run the app’s own tests from a clean directory with the same SDK and toolchain. Inspect what happens when there is no selection and when the workspace path contains spaces.
- Check both the chosen ID and the visible label. A grid comparison alone cannot distinguish records with identical labels.
- For Zig input parsing, split a key sequence across calls to `feed`. Use `timeout` for a lone Esc. Render a frame before sending a click or confirming a new dialog.
- Confirm that an idle step skips drawing. A draw that emits zero bytes is a different result.
- Use an isolated pseudo-terminal for shell integration. Confirm stdout, exit status and terminal restoration on success, Esc and Ctrl+C. A headless test does not exercise the operating system's terminal configuration.

The [documentation test](../tests/documentation.py) compiles and runs the skill examples. See [Zig starters](STARTERS.md), [native SDK installation](INSTALL-NATIVE.md), [deterministic Rust and Go tests](TEST-SCREEN.md), and [pipes and inline views](TERMINAL.md).
