# Running the optional Xterm test on Linux

This test runs Projects, Compose and Editor inside Xterm. It starts an
authenticated virtual X server with `xvfb-run -a`, clears the inherited display
settings and uses a temporary home directory. No desktop session is needed.
The test is separate from the regular build and CI.

On Debian 13, install the test tools and fonts.

```sh
sudo apt install xvfb xauth xterm xdotool xfonts-base fonts-dejavu-core
```

Run from the repository root. Skip the build if you already have these
executables in `zig-out/bin`.

```sh
zig build apps -j1
bash tests/xterm.sh
```

For a packaged SDK, point `--prefix` at the directory containing `bin/`.
To keep PNGs, install ImageMagick and pass a **new** directory name. Omit
`--captures` to run without ImageMagick and save no images.

```sh
sudo apt install imagemagick
bash tests/xterm.sh --prefix dist/linux-x64 --captures ./xterm-shots
```

A successful run prints four PASS lines and, if requested, saves 16 PNGs.

- **Projects**, once in color and once with `NO_COLOR=1`, filters for
  “rank”, opens a review, completes the project, shrinks to 24×10 and
  verifies the filter and completed state after resizing back to 98×24.
- **Compose** checks the shortcut hint at 36×15, submits two lines with
  Ctrl+S and compares redirected stdout byte for byte, including the absence
  of a trailing newline.
- **Editor** edits a temporary file, checks the compact controls at 43×18,
  saves with Ctrl+S and quits with Ctrl+Q. The saved bytes must match exactly.

The test binds F12 inside each test window to Xterm's print action, which
writes visible text to a temporary file. It waits for the expected row count
and labels before continuing. Inspect the optional captures for glyphs,
colors and cursor appearance. For full cell comparisons, see the
[libvterm check](VTERM.md).

The virtual display run has a 60-second timeout. If a screen check fails,
look for the last printed frame and the expected labels in stderr. If no
frame appears, check that Xterm supports the print action and that the
requested executables run on this Linux architecture. Tested with Xterm 398
on Debian 13 x86-64.
