# Build the Tidal Kit website

To try it offline, [download the site archive](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-kit-site-2.1.0.tar.gz), extract it and open `playground.html`.

To build it yourself, run from the repository root with Python 3.9+ and the checked-in JavaScript binding and Wasm file.

```sh
python3 -I tools/site.py --out /tmp/tidal-site
python3 -m http.server 8000 --bind 127.0.0.1 --directory /tmp/tidal-site
```

Choose an empty output directory. **Open `playground.html` directly** in a modern browser for an offline copy with the Wasm, JS modules, styles and notices embedded. It needs no server. The hosted site offers this same file in its footer. For the multi-file `index.html`, serve the folder over HTTP. Open [English](http://127.0.0.1:8000/) or [日本語](http://127.0.0.1:8000/?lang=ja). All runtime paths are relative. Quick start defaults to running the launcher directly in the extracted full SDK’s writable `tidal-kit` directory. The ZIP name follows the version badge. Use the matching release asset when available. GitHub’s automatic source archives omit prebuilt libraries, and 2.0.0 predates the launcher. The **From source** tab clones the matching Git tag and builds native libraries for C, Rust, Go and Python. The links to the manuals follow the repository's main branch.

The examples use the same JS functions for the Wasm render and the displayed code. Copy a sample into an ES module at the repository root to use its relative import. The browser passes values to drawing functions and never evaluates input as code. The SVG download contains the text shown on the screen.

For a local check, install Python Playwright and Chrome or Chromium, then run `python3 -I tests/site_browser.py`. Set `CHROMIUM` to an executable path to override browser discovery. The test builds a fresh copy in a temporary directory and serves it under a subpath. It checks both languages, the interactive controls, local documentation targets and the layout at four widths. It does not install the starter toolchains or run the displayed shell commands.

## Publish with a searchable manual

On GitHub Pages, choose **GitHub Actions** as the source and allow deployments from the `main` branch in the `github-pages` environment. Run **Actions → Publish documentation → Run workflow** on `main`. This flow keeps tag deployments disabled and leaves release assets untouched. It checks the project prefix before publishing, then repeats the browser checks at the public URL and compares the manual revision with the deployed commit.

To reproduce the hosted build locally, install Pandoc and Python packages `lxml` and `playwright`. From a clean checkout, use an empty working directory for the output.

```sh
workdir="$(mktemp -d)"
git archive --format=tar.gz --prefix=tidal-kit/ -o "$workdir/source.tar.gz" HEAD
python3 -I tools/guide/build.py "$workdir/source.tar.gz" "$workdir/guide/index.html" --web --checkout
python3 -I tools/site.py --guide "$workdir/guide" --out "$workdir/public/tidal-kit"
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$workdir/public"
```

From a second shell run `python3 -I tests/pages.py http://127.0.0.1:8000/tidal-kit/ --revision "$(git rev-parse HEAD)"`. The manual includes its search index and articles. Images, downloadable files and source listings load on demand. The standalone playground keeps GitHub links so it works outside the published folder.
