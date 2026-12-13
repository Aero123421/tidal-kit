# Tidal Kit for Python

[English quick start and installation](../bindings/python/README.md)

Python 3.9 以降向けの描画ライブラリです。標準ライブラリの ctypes から Zig の ABI 1 を呼び出します。端末のモード変更や入力の読み取り、出力先の決定はアプリ側で行います。ライブラリ単体での通信や端末への自動書き込みはありません。

1.2.0 の `ui.snapshot()` は画面の全文字を `str` で取得します。行の間は LF、末尾に改行は付きません。スタイルを含まず、次の `ui.render()` の差分は変化しません。

## オフラインで導入する

対応する OS と CPU 向けの wheel に共有ライブラリを同梱しています。Python からのインポート名は `tidal` です。次の例では、展開した Tidal Kit のルートにある `dist/wheels` から、実行環境に合う配布物をインストールします。

```sh
python3 -m venv .venv
.venv/bin/python -m pip install --no-index --no-deps --find-links dist/wheels tidal-kit==2.0.0
.venv/bin/python -c 'from tidal import Tidal; print(Tidal)'
```

Windows では `.venv/Scripts/python.exe` を使用してください。wheel ファイルを個別に取得した場合は `python -m pip install --no-index --no-deps ファイル名.whl` でも導入できます。

| 配布先 | 同梱ファイル | wheel のプラットフォーム |
| --- | --- | --- |
| Linux x86-64 | libtidal.so | linux_x86_64 |
| Linux arm64 | libtidal.so | linux_aarch64 |
| macOS Apple Silicon | libtidal.dylib | macosx_N_0_arm64。N はビルドしたライブラリの最小 OS メジャー版 |
| Windows x64 | tidal.dll | win_amd64 |

ソースツリーからも `python3 bindings/python/demo.py` で試せます。通常は Python ファイルの隣のライブラリを使います。ソースツリーの場合のみ zig-out、対応 OS の dist の順にも探します。独自のライブラリを指定する場合は、信頼できるファイルのパスを `Tidal(..., library=path)` または `Decoder(library=path)` に渡します。

## 既存のアプリに描画を追加する

```python
from tidal import Attr, Mode, Tidal

with Tidal(48, 6, mode=Mode.RGB) as ui:
    ui.clear()
    ui.panel(0, 0, 48, 6)
    with ui.commands() as batch:
        batch.text(2, 1, "進捗 72%", attrs=Attr.BOLD)
        batch.progress(2, 3, 44, 0.72)
    frame = ui.render()
    assert isinstance(frame, bytes)
    assert ui.render() == b""
```

`render()` は前回との差分を ANSI と UTF-8 のバイト列にして返します。出力は独立したコピーで、画面を閉じた後も利用できます。端末をアプリが専有している場合は、`sys.stdout.buffer.write(frame)` の後で `sys.stdout.buffer.flush()` を呼びます。フレームを破棄した場合や出力に失敗した場合は、次の描画の前に `ui.invalidate()` で全体を再送してください。

- 画面の左上が (0, 0) です。寸法は 1〜8,192、総セル数は 1,048,576 以下です。`resize(cols, rows)` で寸法が変わると空の画面になります。
- 色は 0xRRGGBB です。`ui.set_mode("indexed")` で 256 色、`"mono"` でモノクロ、`"rgb"` で RGB に切り替えます。Mode 列挙型も使用できます。
- `ui.measure("海")` は端末の表示列を数えます。`text` は単行に限り、文字列と UTF-8 の bytes を受け取ります。制御文字や不正な符号化は表示時に置き換えます。幅の計算は端末や絵文字の種類により異なる場合があります。
- `line` の座標だけは点字 1 セルを横 2、縦 4 に分割した点単位です。`progress` の値は 0〜1 の範囲に収めます。
- Tidal と Decoder は作成したスレッドで使用します。Tidal は with を使うか、明示的に close してください。

## 複数の命令を一括で送る

```python
from tidal import Batch, Tidal

with Tidal(80, 12) as ui:
    header = Batch().fill(0, 0, 80, 1, bg=0x14253B)
    header.text(2, 0, "SENSOR", bg=0x14253B)
    ui.batch(header)
    ui.batch([
        dict(op="text", x=2, y=3, value="温度 23°C"),
        dict(op="progress", x=2, y=4, width=40, value=0.46),
        dict(op="line", x=4, y=24, x1=90, y1=39, fg=0x69E1E5),
    ])
    frame = ui.render()
```

`Batch` は再利用できます。命令を追加しない限り、変換済みのデータを使います。`ui.commands()` はブロックを正常に抜けるときだけ内部の Batch を送ります。どちらも描画データの送信は `render()` で明示的に行います。1 回の一括呼び出しで使える命令は fill、text、line、progress の最大 16,384 件で、テキストの合計は 1 MiB 以内です。描画コストが ABI の上限を超えた場合は一括呼び出し全体を拒否します。

## キー、マウス、フォーカスと貼り付け

```python
from tidal import Decoder, KeyEvent, PasteEvent

decoder = Decoder(max_paste_bytes=4096)
assert decoder.feed(b"\x1b[") == []
assert decoder.feed(b"A") == [KeyEvent("up")]
assert decoder.feed(b"\x1b[200~abc\x1b[201~") == [PasteEvent(b"abc")]
```

1 回につき最大 65,536 バイトの VT 入力を `feed` に渡します。戻り値は KeyEvent、MouseEvent、FocusEvent、PasteEvent のリストです。続きが届かなければ約 35 ms 後に `timeout()` の結果を処理すると単独の Esc を確定できます。入力元を切り替える前は `reset()` を呼んでください。

貼り付けは端末の bracketed paste が有効なときに識別できます。保持するバイト数は既定 65,536、最大 1,048,576 です。超過時は `truncated` が真になり、終端までの超過分を捨てます。`data` は元のバイト列、`text` は不正な UTF-8 を置換した文字列です。入力は信頼せず、表示には `ui.text` を使ってください。貼り付けの区切りは送信元を保証しません。

## 配布物を再作成する

```sh
python3 bindings/python/build_wheels.py --prefix dist
python3 bindings/python/test_tidal.py
```

Python 標準ライブラリだけで、各プラットフォームの共有ライブラリを wheel に収めます。入力は dist/linux-x64/lib/libtidal.so、dist/macos-arm64/lib/libtidal.dylib、dist/windows-x64/bin/tidal.dll です。`--target linux-x64` のように対象を選択できます。出力先を変更する場合は `--out-dir` を使用します。ビルド補助スクリプトはリモートへの送信や公開を行いません。
