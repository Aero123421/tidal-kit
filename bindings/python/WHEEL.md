# Tidal Kit for Python

Build interactive terminal apps, test keyboard and mouse input offscreen,
or export a frame as SVG. This wheel includes both native libraries for
its target platform and type annotations for the `tidal` package. Use
64-bit Python 3.9 or later with `ctypes`. No compiler or extra Python
packages are needed.

## Install

Use a fresh virtual environment on Linux with glibc 2.17+ (x86-64 or
arm64), macOS 13+ on Apple silicon, or Windows x64.

```sh
python -m pip install tidal-kit
```

The distribution is named `tidal-kit`. Import it as `tidal`.
If pip cannot find a matching wheel, check your Python version and
architecture with `python -c "import platform; print(platform.python_version(), platform.machine())"`.
These wheels do not target Alpine Linux with musl or Intel Macs.

## Try the installed examples

Use the Python interpreter where you installed `tidal-kit`. These commands
print plain UTF-8 previews and exit, even with stdin closed. Both need
stdout. If stdout is unavailable or a write fails, the examples exit
with status 1. Diagnostics go only to stderr.

```sh
python -m tidal.examples.counter --snapshot
python -m tidal.examples.snippets --snapshot --filter meeting
```

In a terminal, omit `--snapshot` to interact. Press Enter or click to
increment the counter. In the editor, press Enter to insert the selected
snippet and Ctrl+S to print the draft. Esc exits either app.

To find a working example you can copy and edit, run
`python -c "from tidal.examples import counter; print(counter.__file__)"`.

## Draw your first frame

Save this as `status.py` and run `python status.py`. Open `status.svg` in
a browser. The grid and its snapshots work without an attached terminal.

```python
from pathlib import Path
from tidal import Tidal

with Tidal(24, 2) as ui:
    ui.clear()
    ui.text(0, 0, "Upload  3 of 4", fg=0x69E1E5)
    ui.progress(0, 1, 24, 0.75)
    svg = ui.snapshot_svg()

Path("status.svg").write_text(svg, encoding="utf-8")
```

Use `App` for a live terminal loop, `TestScreen` for reproducible input
tests, and `PixelSurface` to draw or load images. For local API reference,
run `python -m pydoc tidal.Tidal`.

## 日本語のクイックスタート

この wheel は対象環境用の共有ライブラリと型情報を同梱しています。
`ctypes` が使える 64 ビット版 Python 3.9 以降で動作します。
上の `python -m tidal.examples.counter --snapshot` で動作を確認できます。
`--snapshot` を外すと端末で操作できます。カウンターは Enter または
クリックで加算します。スニペットエディターは Enter で挿入し、
Ctrl+S で下書きを出力します。どちらも Esc で終了します。
標準入力が閉じていてもプレビューを出力できます。標準出力に書き込めないときの
終了コードは 1 です。診断メッセージは標準エラー出力だけに書き込みます。

上の Python コードを `status.py` に保存し、`python status.py` を実行すると、
端末を開かずに進捗を描画できます。作成した `status.svg` をブラウザーで開いてください。
