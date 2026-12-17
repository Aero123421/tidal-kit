# Build the Tidal Kit website

Run from the repository root with Python 3.9+ and the checked-in JavaScript binding and Wasm file.

```sh
python3 -I tools/site.py --out /tmp/tidal-site
python3 -m http.server 8000 --bind 127.0.0.1 --directory /tmp/tidal-site
```

Choose an empty output directory. Serve it over HTTP because browsers restrict module imports and Wasm loading on local file URLs. Open [English](http://127.0.0.1:8000/) or [日本語](http://127.0.0.1:8000/?lang=ja). All runtime paths are relative. Quick start defaults to running the launcher directly in the extracted full SDK’s writable `tidal-kit` directory. The ZIP name follows the version badge. Use the matching release asset when available. GitHub’s automatic source archives omit prebuilt libraries, and 2.0.0 predates the launcher. The **From source** tab clones the matching Git tag once published and builds native libraries for C, Rust, Go and Python. The links to the manuals follow the repository's main branch.

The examples use the same JS functions for the Wasm render and the displayed code. Copy a sample into an ES module at the repository root to use its relative import. The browser passes values to drawing functions and never evaluates input as code. The SVG download contains the text shown on the screen.

For a local check, install Python Playwright and Chrome or Chromium, then run `python3 -I tests/site_browser.py`. Set `CHROMIUM` to an executable path to override browser discovery. The test builds a fresh copy in a temporary directory and serves it under a subpath. It checks both languages, the interactive controls, local documentation targets and the layout at four widths. It does not install the starter toolchains or run the displayed shell commands.
