# Tidal Kit for Python

[English quick start and installation](../bindings/python/README.md) · [翻訳したラベルを計測し、PNG に保存する](LABELS.ja.md)

Python 3.9 以降向けの描画ライブラリです。標準ライブラリの ctypes から Zig の ABI 1 を呼び出します。`Tidal` 単体では端末への入出力は行いません。端末の設定、入力待ち、表示と復元をまとめて任せる場合は `App` を使います。

`ui.snapshot()` は画面の全文字を `str` で取得します。行の間は LF、末尾に改行は付きません。スタイルを含まず、次の `ui.render()` の差分は変化しません。

## アプリのひな形を作る

展開したフル SDK のルートで、`ctypes` が使える 64 ビット版 Python 3.9 以降を使います。Windows x64 では `python3` を `python` に読み替えてください。[環境を確認](DOCTOR.ja.md)してから、新しいディレクトリを指定します。テストとプレビューには端末も pip でのインストールも不要です。

**ソースから始める場合**は、先に[共有ライブラリをビルド](#ソースツリーで試す)し、以下の `doctor.py` と `new.py` の各コマンドの末尾に `--prefix zig-out` を付けます。

```sh
python3 tools/doctor.py python --template snippets
python3 tools/new.py python my-notes --template snippets
cd my-notes
python3 -m unittest test_snippets
python3 snippets.py --snapshot
```

端末で `python3 snippets.py` を実行し、`meeting` と入力して Enter で議事録のひな形を挿入します。**No matches** と出たら Ctrl+U で検索語だけを消せます。**Clear** は下書きを消す前の確認を開きます。下書きを編集して Ctrl+S を押すと、端末を復元してから本文を出力します。Esc で取り消します。リダイレクト時は既定でプレビューを表示します。端末で編集して結果をファイルに保存するには `python3 snippets.py -i > draft.txt` を使います。

移動するときは、対象環境用の共有ライブラリ 2 個とライセンスを含む `tidal/` をスクリプトの隣に置きます。SDK のルートで `python3 tools/new.py python my-counter` を実行すると、Enter またはクリックで数える小さなアプリと `test_counter.py` が生成されます。

### 既存のアプリに組み込む

SDK のルートで `python3 tools/new.py python my-deps --library` を実行します。手元のビルドを使う場合は `--prefix zig-out` を付けます。`from tidal import Tidal` で読み込めるよう、起動方法に合わせて `my-deps/tidal/` をフォルダごとコピーします。

| 起動方法 | `tidal/` の配置先 |
| --- | --- |
| `python3 report.py` | `report.py` と同じディレクトリ |
| `invoice/__main__.py` があるプロジェクトのルートで `python3 -m invoice` | `invoice/` と同じ階層のプロジェクトルート |

インストールして使う CLI には、コマンドと同じ環境に次の手順で wheel を導入します。

## オフラインで導入する

対応する OS と CPU 向けの wheel に共有ライブラリを同梱しています。Python からのインポート名は `tidal` です。次の例では、展開した Tidal Kit のルートにある `dist/wheels` から、実行環境に合う配布物をインストールします。

```sh
python3 -m venv .venv
.venv/bin/python -m pip install --no-index --no-deps --find-links dist/wheels tidal-kit==2.0.0
.venv/bin/python -m tidal.examples.counter --snapshot
.venv/bin/python -m tidal.examples.snippets --snapshot --filter meeting
```

Windows では `.venv/Scripts/python.exe` を使用してください。wheel ファイルを個別に取得した場合は `python -m pip install --no-index --no-deps ファイル名.whl` でも導入できます。

どちらの例も wheel に同梱されており、SDK の外でも実行できます。最初の例は 0 のカウンター、次の例は **Meeting notes** を選択した画面を出力します。端末で `--snapshot` を外すと、カウンターでは Enter またはクリックで加算でき、エディターでは Enter でスニペットを挿入できます。Esc で終了します。

標準入力が閉じていても、どちらの例もプレビューを出力します。端末が接続されていれば、`python -m tidal.examples.snippets -i` で編集しながら下書きを別のコマンドに渡せます。標準出力が使えないときや、パイプの切断などで書き込みに失敗したときの終了コードは 1 です。診断メッセージは標準エラー出力だけに書き込みます。

自分のアプリに流用するには `.venv/bin/python -c "from tidal.examples import counter; print(counter.__file__)"` で場所を調べ、表示されたファイルをプロジェクトにコピーします。同じ Python 環境でコピーしたファイルを実行してください。

展開した SDK から直接導入する場合は、仮想環境を有効にし、SDK のルートで次を実行します。ローカルでのビルドに対応した pip 21.3 以降を使います。Python のビルド用パッケージや外部レジストリへの接続は不要です。

```sh
python -m pip install --no-index --no-deps ./bindings/python
```

### ソースから直接インストールする

仮想環境を有効にし、`--config-settings` に対応した pip と PATH 上の Zig 0.14.1 を使います。リポジトリのルートで次を実行します。

```sh
zig build native pixels -Doptimize=ReleaseSafe
python -m pip install --no-index --no-deps --config-settings=tidal-prefix=zig-out ./bindings/python
```

配布済みの wheel とバージョン番号が同じことがあります。すでに導入したものを入れ替える場合は pip に `--force-reinstall` を付けます。

`tidal-prefix` を省略すると、以前の配布物が残っていても `dist/<host>` の共有ライブラリを優先します。そこになければ Zig でビルドします。相対パスの起点はリポジトリのルートです。`bindings/python` はソースツリー内に置いたままにします。

wheel と生成したプロジェクトには `py.typed` を含めています。`tidal` から `Event` と `Action`、`typing` から `Optional` をインポートすると、イベントハンドラーを `def update(event: Event) -> Optional[Action]` と書けます。`isinstance(event, KeyEvent)` でキー入力かどうかを判断してから、キー固有の値を読みます。[型検査の実例](../tests/python_consumer.py)も参照してください。

| 配布先 | 同梱ファイル | wheel のプラットフォーム |
| --- | --- | --- |
| Linux x86-64 | libtidal.so、libtidal_pixels.so | linux_x86_64 |
| Linux arm64 | libtidal.so、libtidal_pixels.so | linux_aarch64 |
| macOS Apple Silicon | libtidal.dylib、libtidal_pixels.dylib | macosx_N_0_arm64。N はビルドしたライブラリの最小 OS メジャー版 |
| Windows x64 | tidal.dll、tidal_pixels.dll | win_amd64 |

画像用ライブラリは最初に `PixelSurface`、[画像の表示や色の選択に使う `ImageViewport`](VIEWPORT.ja.md) または `VectorPath` を作成したとき、`Transform` に問い合わせたとき、または `Gradient.sample` を呼び出したときに読み込みます。通常は Python ファイルの隣のライブラリを使います。ソースツリーの場合のみ zig-out、対応 OS の dist の順にも探します。独自のライブラリを指定する場合は、信頼できるファイルのパスを `Tidal(..., library=path)`、`App(library=path)`、`Decoder(library=path)` または `PixelSurface(..., library=path)` に渡します。

## スクリプトで候補を 1 件または複数選ぶ

次の例を `choose.py` に保存し、端末で `.venv/bin/python choose.py > job.txt` を実行します。Windows では `.venv\Scripts\python.exe choose.py > job.txt` を使います。文字を入力して絞り込み、矢印キーかクリックで行を選び、Enter で確定します。ファイルにはジョブの ID だけが入ります。

```python
import sys
from tidal import pick

if sys.stdout is None:
    raise SystemExit("stdout is unavailable")

jobs = [("build", "Build"), ("unit", "Unit tests"), ("smoke", "Smoke tests")]
labels = [label for _, label in jobs]
index = pick(
    labels, controlling_tty=True, handle_signals="cli"
)
if index is not None:
    print(jobs[index][0])
```

複数選択では **Tab** で項目を選び、**Enter** で確定します。この例は選んだジョブの ID を 1 行に 1 件ずつ出力します。

```python
from tidal import pick_many

jobs = [("build", "Build"), ("unit", "Unit tests"), ("smoke", "Smoke tests")]
labels = [label for _, label in jobs]
indices = pick_many(
    labels,
    controlling_tty=True,
    handle_signals="cli",
)
if indices is not None:
    for index in indices:
        print(jobs[index][0])
```

- 同じラベルが複数あっても、元の順序に基づく 0 始まりのインデックスが返ります。先頭の 0 も有効なので `is not None` で判定します。検索中の Esc、Ctrl+C、EOF ではチェックを含めて選択を破棄し、`None` を返します。`"cli"` で貼り付けが止まったときは、500 ミリ秒以上入力せずに待ち、Ctrl+C だけを押すと取り消せます。
- `pick_many` では Tab でチェックを切り替えて次へ進み、F2 やクリックでその行を切り替えます。Ctrl+T は一致する全行の切り替え、Space は検索文字の入力です。Enter で非表示のチェックを含むインデックスを元の順序でタプルにして返します。検索中にチェックが 0 件なら現在の行を選びます。
- このチェックアウトのライブラリでは、`pick_many` で **F3** を押すと、検索で隠れた項目も含めてチェックした行を入力順に見直せます。**F2** でチェックを外し、もう一度押すとその場で戻せます。1 件以上残っていれば **Enter** で確定できます。**Esc** または **F3** で変更を保ったまま元の検索に戻ります。検索中にもう一度 Esc を押すと中止します。旧ライブラリでは従来の操作のままです。
- ラベルは 1～131,072 件で、各ラベルの区切りを含め UTF-8 で合計 16 MiB 以内です。候補が空の場合や NUL を含む場合は端末を開く前に `ValueError` が発生します。検索文字列は UTF-8 で 1,024 バイト以内です。貼り付け時には末尾の改行 1 つ（CR、LF、CRLF）を取り除きます。入力が拒否されたら、編集するか選択を移動してから確定します。
- いずれも `App` で端末を開き、復元してから結果を返します。既定では標準入力と標準出力の両方に端末が必要です。パイプを使う場合は `controlling_tty=True` を指定します。端末を確保または復元できない場合は `OSError` が発生します。Linux と macOS では `inline_rows=4` で 4 行を確保し、マウス入力を無効にできます。
- シグナルは既定で呼び出し元が管理します。単独の CLI ではメインスレッドで `handle_signals="cli"` を指定すると、`App` が処理した SIGTERM または SIGHUP に対し、復元後に `SystemExit(128 + signum)` が発生します。Windows のシグナル処理は変わりません。既存のアプリには `Picker` または `MultiPicker` を組み込みます。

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

### 画面を SVG に保存する

`Tidal` と `TestScreen` の `snapshot_svg()` は、現在のカラーモードで描画した画面を SVG の文字列として返します。端末を開かずに実行でき、UTF-8 で保存したファイルをブラウザーで直接開けます。

```python
from pathlib import Path
from tidal import Tidal

with Tidal(24, 3) as ui:
    ui.clear()
    ui.text(1, 0, "処理待ち  ⣀⡤⠒⠉")
    ui.progress(1, 1, 22, 0.75)
    svg = ui.snapshot_svg(vector_dots=True)

Path("queue.svg").write_text(svg, encoding="utf-8")
```

1 セルは SVG 上で幅 10、高さ 20 です。文字の表示には閲覧環境のフォントを使います。点字でグラフを描くときは `vector_dots=True` で各点を円に変換できます。点字の文章には既定値を使います。出力の上限は 64 MiB です。`tidal_snapshot_svg` のない旧ライブラリで呼び出すと `NotImplementedError` が発生します。

## 一覧と詳細を画面幅に合わせて切り替える

**v2.0.0 公開後の開発版向けです。** 配布済みの wheel には `DesignSystem`、ワークスペースの部品、`HintBarOptions` は含まれません。v2.0.0 では [1 行の操作案内](../bindings/python/README.md#fit-keyboard-shortcuts-in-one-row) に `ui.hints` を使えます。[ソースツリーで試す](#ソースツリーで試す)の手順で同じ版の Python モジュールと共有ライブラリを使ってください。次の例は対話用の端末を開かずに 2 つの画面を出力します。幅が 80 桁を下回ると詳細が隠れ、一覧の Hill は選択したままです。コードをリポジトリ直下の `routes.py` に保存し、ビルド後に POSIX シェルで `PYTHONPATH=bindings/python python3 routes.py` を実行します。Windows のコマンドプロンプトでは `set PYTHONPATH=bindings\python` に続けて `python routes.py` を実行します。

```python
from tidal import Attr, DesignSystem, Hint, HintBarLayout, HintBarOptions, PartPatch, Theme, Tidal

theme = Theme.preset("harbor")
system = DesignSystem(theme=theme, styles=(PartPatch("title", add=Attr.ITALIC),))
items = [Hint("Enter", "Open", "", 10), Hint("?", "Help"), Hint("q", "Quit", "", 9)]
options = HintBarOptions(theme=theme, primary=0, trailing=1, gap=2, keep_gap=True)


def draw(ui: Tidal, selected: int) -> HintBarLayout:
    stops = (("Bay", "D5", 26), ("Hill", "A2", 18), ("Port", "B2", 33))
    ui.clear(theme.bg)
    bottom = ui.height - 1
    panes = system.split((0, 0, ui.width, bottom))
    body = ui.workspace_panel(*panes.list, "Routes", system=system)
    routes = ui.view(*body)
    for y, (name, gate, minutes) in enumerate(stops):
        active = y == selected
        routes.workspace_row(0, y, body.width, 1, name, meta=gate if active else "",
                             selected=active, focused=active, system=system)
    if panes.detail is not None:
        name, gate, minutes = stops[selected]
        preview = ui.workspace_panel(*panes.detail, name, system=system)
        ui.workspace_heading(*preview, f"Gate {gate}", meta=f"{minutes} min", system=system)
    return ui.hint_bar(0, bottom, ui.width, 1, items, options)


for width in (80, 36):
    with Tidal(width, 6) as ui:
        bar = draw(ui, selected=1)
        assert "A2" in ui.snapshot()
        assert ("Gate A2" in ui.snapshot()) == (width >= 80)
        key = bar.slots[0].key
        assert bar.hit(key.x, key.y) == 0
        print(ui.snapshot())
```

`workspace_panel` は枠の内側を画面全体の座標で返します。ルート画面の `ui.view(*body)` で切り出してから、内側の左上を基準に各行を描きます。狭い画面で詳細だけを表示するには、`split` に `detail_only=True` を渡し、`panes.list.width == 0` なら一覧の描画を省きます。選択位置はアプリ側に保持します。詳細にフォーカスを移すときは選択行の `selected` を保ち、`focused` だけを外します。

通常は操作案内の間隔が 1 桁まで縮みます。`HintBarOptions(gap=2, keep_gap=True)` なら同じ行に並ぶ項目間に最低 2 桁を確保し、必要に応じて説明を短くしたり優先度の低い項目を隠したりします。`[Hint("x"), Hint("q", priority=10)]` の場合、幅 3 桁では `q` だけ、4 桁なら両方が表示されます。`gap=0` は既定の 2 桁を指定する意味です。区切り文字が広いときは、収まる範囲で間隔を広げます。ピクセル描画にも同じ設定を使えます。

キー入力とクリックはアプリで処理します。最下行のクリックを `bar.hit(event.x, 0)` に渡すと、元の項目の添字または `None` が返ります。画面サイズが変わったら描き直し、最新の座標を使います。[操作案内の設定と描画](../bindings/python/README.md#style-and-wrap-shortcuts)も参照してください。

### ショートカットの説明をページごとに表示する

開発版では、最下行の操作案内と同じ `Hint` の一覧から、幅が足りずに隠れた項目も含めて説明を元の順序で表示できます。次の例は操作案内の上に 2 ページ目を描きます。キー入力はアプリで処理します。古い共有ライブラリでガイドを呼ぶと `NotImplementedError` になります。

```python
from tidal import GuidePosition, Hint, HintBarOptions, Tidal, measure_hint_guide

items = [Hint("o", "Open selected file", "Open"), Hint("s", "Save changes", "Save"),
         Hint("?", "Show all shortcuts", "Help"), Hint("q", "Quit editor", "Quit")]
bar = HintBarOptions(disabled=(1,))
with Tidal(28, 3) as ui:
    ui.hint_bar(0, 2, 28, 1, items, bar)
    page = measure_hint_guide(items, 28, 2, first=GuidePosition(), disabled=bar.disabled)
    page = ui.hint_guide(0, 0, 28, 2, items, first=page.page_down, disabled=bar.disabled)
    assert (page.first.item, page.end) == (2, 4)
    print(ui.snapshot())
```

次の描画時に `first` に渡す値は、上下キーなら `page.previous` と `page.next`、ページ移動なら `page.page_up` と `page.page_down`、先頭と末尾なら `GuidePosition()` と `page.last` です。画面が一時的に隠れたときの表示位置は 0 になるため、リサイズ時は指定した位置をそのまま保持します。各位置は 0 始まりの `(項目番号, 行番号)` で、1 項目が表示領域より高い場合だけ行単位で移動します。高さ 0 で計測すると、必要な行数を `total_rows` で確認できます。

画面やキャンバスでは指定範囲の表示可能な部分を消去して描きます。`label_x` は範囲内での説明の開始列で、キーと説明を縦に並べる場合は 0 です。間隔 `gap` と説明の最小幅 `min_label` の既定値は 2 桁と 12 桁です。`system=DesignSystem(...)` でキーには `title`、説明には `body` のスタイルを適用できます。上限は 64 項目、短縮表示を含めて UTF-8 で合計 1 MiB です。

## 標準エラー出力に進捗を表示する

`render_live()` は独立したバイト列を返します。次の例を `progress.py` に保存して VT 対応端末で `.venv/bin/python progress.py` を実行すると、1 行の進捗を更新します。標準入力と標準出力はパイプに使えます。`.venv/bin/python progress.py 2> progress.txt` で標準エラー出力を保存すると、`Saved a.txt` と `Copy 2/2` だけが 1 行ずつ書き込まれます。端末の幅が 13 列未満の場合も同じです。

```python
import sys
from tidal import Mode, Tidal, live_size

err = sys.stderr
out = getattr(err, "buffer", None)
tty = out is not None and err is sys.__stderr__ and not err.closed and err.isatty()
size = live_size() if tty else None
plain = size is None or size[0] < 12 or size[1] < 1

def emit(data):
    if err is None or err.closed:
        return
    if out is None:
        err.write(data.decode("utf-8"))
    else:
        out.write(data)
    err.flush()

with Tidal(12, 1, mode=Mode.detect()) as ui:
    ui.text(0, 0, "Copy 1/2")
    emit(ui.render_live(plain=plain))
    emit(ui.render_live("log", "Saved a.txt", plain=plain))
    ui.text(0, 0, "Copy 2/2")
    emit(ui.render_live("finish", plain=plain))
```

- `live_size()` はプロセスの標準エラー出力、`live_size("stdout")` は標準出力を調べます。標準入力がパイプでも使えます。戻り値は使用可能な列数と行数の組で、折り返しを防ぐため右端の 1 列をすでに差し引いています。出力がリダイレクトされた場合、`TERM=dumb` の場合、寸法が不明な場合、Windows で VT 処理が無効な場合、問い合わせに対応していない旧ライブラリでは `None` を返します。
- Python で `sys.stderr` を差し替えてもプロセスの出力先は変わりません。例ではストリーム自体を確認し、`io.StringIO` などに差し替えた場合はプレーンテキストを使います。
- 新しい行の先頭から始め、そこから下を専有します。長時間の処理では更新のたびに寸法を確認し、端末とグリッドの上限に収めます。途中でプレーン出力に切り替える前に進捗を消します。
- `"update"` は変更箇所を描画し、変更がなければ `b""` を返します。`"log"` は進捗の上に 1 行追加して進捗を描き直します。文字列を渡せるのはログだけで、UTF-8 で 1 MiB 以内です。端末の制御文字や改行は代替文字に置き換えます。
- `"finish"` は最新の表示を残して次の行へ移り、`"clear"` は進捗を消します。別の描画方法に切り替える前にどちらかを使います。書き込みが途中で失敗したら、新しい行の先頭に移動して `ui.invalidate()` を呼び、再描画します。
- プレーン出力は端末用の差分を消費しません。更新と消去は `b""` を返し、ログの末尾には LF が付きます。終了時には各行末の ASCII スペースを除き、空行を含めて 1 行ごとに LF を付けます。
- `tidal_render_live` を持たない旧ライブラリでは、この呼び出しで `NotImplementedError` が発生します。最終結果の出力には `snapshot()` を使えます。

## 数値に色を付けて詳細をスクロールする

```python
from tidal import Attr, Tidal, color_scale, ink, wrapped_height

scale = color_scale([0x17546B, 0xFFB441], 101)
details = "ドライブ 2\nバックアップが必要です"
with Tidal(12, 3, mode="indexed") as ui:
    bg = scale[85]
    fg = ink(bg, 0, 0xFFFFFF, ui.mode)
    ui.text(0, 0, "85%", bg=bg, fg=fg, attrs=Attr.BOLD)
    assert wrapped_height(details, ui.width) == 3
    rows = ui.wrapped_text(0, 1, ui.width, 2, details, offset=1)
    assert rows == 2
    print(ui.snapshot())
```

配色は描画ループの外で一度だけ作成します。`color_scale` は 1～256 色の RGB を等間隔に配置して OKLab で補間し、1～65,536 色の RGB をリストで返します。`ink(bg, dark, light, mode)` は RGB または標準の xterm パレットでコントラストが高い方を選び、同値またはモノクロの場合は `dark` を返します。基準を満たすかは `contrast_ratio(a, b, mode)` で確認できます。モノクロでは `None` です。

高さは実際に表示できる幅（0～8192）で測り、必要なら `max_rows` で上限を指定します。計測も描画も最大 1 MiB の UTF-8 テキスト（`str` または `bytes`）を受け取り、既定は `wrap="word"` です。字下げを残すには両方に `wrap="glyph"` を指定します。`offset` は空行を含む折り返し後の行数です。幅に収まらない文字は `…` になります。未使用のセルは更新されないので、再描画の前に古い文字を消してください。

## 色付きログを表示してセルを確認する

ANSI で装飾されたログには `ansi_line()` を使います。通常の `text()` は ANSI を解釈しません。

```python
from tidal import Attr, Tidal

line = "\x1b[1m海\x1b[0m ok"
with Tidal(12, 1) as ui:
    width = ui.ansi_width(line)
    drawn = ui.ansi_line(0, 0, line, colors="foreground")
    assert drawn == width == 5
    lead, tail = ui.cell_at(0, 0), ui.cell_at(1, 0)
    assert lead is not None and lead.attrs & Attr.BOLD
    assert tail is not None and tail.width == 0
    ui.set_text_cursor(width, 0)
    assert ui.text_cursor == (5, 0)
    ui.clear_text_cursor()
```

どちらのメソッドも最大 1 MiB の `str` または UTF-8 の `bytes` を受け取り、最初の LF で終了します。タブは次の `tab_stop` の倍数まで進みます（既定値 4、範囲 0〜255、0 は 1 扱い）。`ansi_width()` は行全体の幅を返します。`ansi_line()` は先頭から `scroll` セルを飛ばし、最大 `max_width` セルを描いて実際の描画幅を返します。幅 2 の文字が片側しか収まらない場合は、同じ装飾の空白を描きます。

入力のエスケープシーケンスは端末に転送しません。端末操作やリンク先 URL は読み飛ばし、リンクの表示文字は残します。**色や装飾で文字を見えにくくすることは可能です。** 既定の `colors="all"` は対応する SGR の色と属性を反映し、`"foreground"` は元の背景色と反転設定を保ちます。信頼できないログには `colors="plain"` を使い、`fg`、`bg`、`attrs` を自分で指定してください。

`Tidal` と `TestScreen` の `cell_at(x, y)` と `text_cursor` は次の差分に影響を与えません。`Cell` は変更できないコピーで、`text`、`width`、端末向けに変換する前の RGB 値 `fg` と `bg`、属性 `attrs` を持ちます。幅 2 の文字の後半は空文字で幅 0 です。座標には非負整数を指定します。画面外や高解像度画像の表示を予約した位置では `None` が返ります。カーソルの指定位置は画面内の `(x, y)`、非表示なら `None` です。`ui.clear()` と `ui.clear_text_cursor()` はどちらもカーソルを隠します。

### 長いログ行を横スクロールして検索する

[このチェックアウトの Python モジュールと共有ライブラリ](#ソースから直接インストールする)を使います。配布済みの v2.0.0 の wheel では `ansi_line()` を使ってください。

同じ行を繰り返し描くときは、レコードごとに `IndexedLine` を一度だけ作ります。文字列または任意のバイト列（入力全体で最大 1 MiB）の先頭行をコピーし、画面がなくても幅の取得と検索ができます。次の例ではタブの後から始まり、色のリセットをまたぐ文字列を強調します。

```python
from tidal import Attr, IndexedLine, Style, Tidal

raw = "trace\t\x1b[31m東京\x1b[0m FAILED retry"
with IndexedLine(raw) as line, Tidal(12, 2) as ui:
    hit = line.find("東京 failed")
    assert hit is not None and line.width == 25
    line.draw(ui, colors="plain", ellipsis=True)
    line.draw(ui.view(0, 1, 12, 1), scroll=hit.start, colors="plain",
              highlight=hit, highlight_style=Style(0, 0xFFCC88, Attr.BOLD), ellipsis=True)
    assert ui.snapshot().splitlines()[1] == "東京 FAILED…"
```

`line.find("failed", case_sensitive=True)` は上の行では `None` を返します。最後の一致を得るには `line.find("failed", backward=True)` を使います。通常の検索だけに対応した旧ライブラリでどちらかを有効にすると `NotImplementedError` になります。

`find()` はタブを空白に展開し、表示される文字だけを Unicode の単純ケースフォールディングで検索します。検索語は UTF-8 で最大 512 バイトです。検索語が空のときや一致しないときは `None`、一致したときは最初の範囲を `AnsiMatch(start, end)` で返します。位置はスクロール前の表示列で、`end` は含みません。

`draw()` は描いたセル数を返します。`highlight_style` を省略すると、一致部分の文字色と背景色を基本色から入れ替え、属性を解除します。`ellipsis=True` は右端の省略を `…` で示します。このチェックアウトの Python モジュールと索引機能のない共有ライブラリを組み合わせると、`IndexedLine` の作成時に `NotImplementedError` が発生します。

## 差分の選択行にコメントを付ける

このチェックアウトの Python モジュールとライブラリでは、`DiffView.row(index)` で統一差分の 1 行を変更不可の `DiffRow` として取得できます。選択や検索の強調表示は変わりません。左右に分割して表示しても削除行と追加行には別々の番号があるので、同じパッチ内のコメントを行番号で管理できます。

```python
from tidal import DiffView

patch = "--- a/retry.py\n+++ b/retry.py\n@@ -8 +8 @@\n-limit = 3\n+limit = 5\n"
comments = {}
with DiffView(patch, split=True) as review:
    review.find("limit = 5")
    index = review.info.selected
    row = review.row(index) if index is not None else None
    if row is not None and row.kind == "added":
        comments[row.index] = (row.path, row.new_line, "5 回にした理由は？")

assert comments[2] == ("b/retry.py", 8, "5 回にした理由は？")
```

`index` と `hunk` は 0 始まり、変更前後の行番号 `old_line` と `new_line` は 1 始まりで、対応する行がない側は `None` です。`kind` が `context`、`added`、`removed` なら `text` は先頭の差分記号を除いた本文です。`header` と `note` は接頭辞を含みます。いずれも改行は除かれます。

文字列はビューを閉じた後も使えます。`path` はパッチ中のラベルで、削除ファイルでは変更前の名前、ファイル見出しがない場合は `(patch)` です。ファイルを開くためのパスとして使わないでください。`text` と `path` には NUL や制御文字が含まれ得るため、端末に直接出力しないでください。末尾を超えると `row` は `None` を返します。旧ライブラリではこのメソッドは `NotImplementedError` を送出します。

## 対話型アプリを実行する

端末で `python3 bindings/python/preview.py -i` を実行します。PNG のパスも指定できます。**f** キーかクリックで画像の収め方を切り替え、カラー表示では **m** で最下行に示された次の表示方式に切り替えます。**q** で終了します。以下を `counter.py` として保存すると、端末では対話操作、リダイレクト時にはプレーンテキスト出力を試せます。

```python
import sys
from tidal import Action, App, KeyEvent, MouseEvent, Tidal

count = 0

def draw(ui):
    ui.clear()
    ui.text(0, 0, f"Count {count}   Enter or click   Esc quit")

def on_event(event):
    global count
    if event == KeyEvent("escape"):
        return Action.QUIT
    if (event == KeyEvent("enter") or
            (isinstance(event, MouseEvent) and event.kind == "press" and event.button == "left")):
        count += 1
        return Action.REDRAW

if sys.stdout is None:
    raise SystemExit("stdout is unavailable")
if sys.stdin is not None and sys.stdin.isatty() and sys.stdout.isatty():
    with App(mouse=True, handle_signals="cli") as app:
        app.run(draw, on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)
else:
    with Tidal(40, 1) as ui:
        draw(ui)
        print(ui.snapshot())
```

- `App` は `with` に入ると端末を専有し、コールバックで例外が起きてもブロックを抜けるときに復元します。ブロックを開始したスレッドから `run` を 1 回だけ呼びます。端末を確保できない場合は `OSError` が発生します。標準出力への書き込みはブロックの外で行います。
- `draw(ui)` は自動でサイズを調整した画面を受け取ります。画面全体を描いて `None` を返します。描画中に画面を閉じたりサイズを変えたりすると、`App` と `TestScreen` のどちらでも `RuntimeError` が発生します。表示と解放はループに任せます。コールバックで例外が発生し、端末の復元にも失敗した場合は、元の例外を捕捉できます。復元の失敗は例外の注記または例外チェーンで確認できます。
- `on_event` は `KeyEvent`、`MouseEvent`、`FocusEvent`、完結した `PasteEvent` を受け取り、`Action.REDRAW`、`Action.QUIT`、`Action.IGNORE` または `None` を返します。貼り付けの保持上限は既定 65,536 バイト、`max_paste_bytes` で最大 1 MiB まで指定できます。`event.truncated` を確認し、貼り付けはデータとして扱います。未完の貼り付けは終了時に破棄します。
- 定期更新は既定で無効です。`App(tick_ms=250)` と `app.run(draw, on_event, on_tick=update)` を組み合わせるとフォーカス中に定期的に `update()` を呼びます。初回は最初の描画前に呼びます。フォーカスを失うと停止し、復帰すると再描画前にすぐ呼びます。戻り値はイベント処理と同じです。
- 既定では Ctrl+C を押すと `on_event` を呼ばずに終了します。コピーや入力の消去、操作の取り消しに使うには、`App` と `TestScreen` の両方に `quit_on_ctrl_c=False` を指定します。`KeyEvent("char", "c", ctrl=True)` を処理し、Esc など別の終了キーも用意します。asyncio のワーカースレッドでも同じです。貼り付けに含まれる Ctrl+C は、後述の `"cli"` での中断操作を除き、`PasteEvent` のデータとして届きます。プロセスのシグナルやタスクのキャンセルには影響しません。
- EOF や別スレッドからの `app.stop()` で入力待ちを終了できます。既定ではシグナル処理をホストに任せます。入力待ちの間も最大 200 ミリ秒ごとに Python に制御が戻ります。
- `Mode.detect()` で既定の配色を確認できます。空でない `NO_COLOR` または `TERM=dumb` でモノクロを選びます。次に `COLORTERM` の truecolor または 24bit と、空でない `WT_SESSION` を確認して RGB を選びます。残りは `TERM` が -256color で終われば 256 色、それ以外は RGB です。`mode` で明示指定もできます。
- 既定の `App()` は標準入力と標準出力の両方が端末である必要があります。`App(controlling_tty=True)` なら標準入出力をパイプに使えます。Linux と macOS ではフォアグラウンドの `/dev/tty`、Windows ではプロセスが接続しているコンソールの `CONIN$` と `CONOUT$` を開きます。制御端末やコンソールがない場合は、新規に作成せず `OSError` を送出します。
- `inline_rows=1..8192` は Linux と macOS のみ対応し、プロンプトの下に行を確保します。マウス入力とは併用できません。Windows では既定の `inline_rows=0` で全画面表示を使用してください。

### POSIX のシグナルで CLI を終了する

Linux と macOS で、シグナルを自分で管理する単独の CLI では、メインスレッドで次の設定を使えます。上のカウンターと同じコールバックを使い、結果の確定や出力の前に `with` を抜けて終了理由を確認します。

```python
from typing import Callable, Optional
from tidal import Action, App, Event, Tidal

def run_cli(draw: Callable[[Tidal], None],
            on_event: Callable[[Event], Optional[Action]]) -> None:
    with App(mouse=True, handle_signals="cli") as app:
        app.run(draw, on_event)
    if app.termination_signal is not None:
        raise SystemExit(128 + app.termination_signal)
```

- すべての対応環境で `handle_signals="cli"` には同梱のネイティブライブラリが必要です。貼り付けが途中で止まったときは、500 ミリ秒以上入力せずに待ち、Ctrl+C だけを押します。Windows ではコンソールの Ctrl+C キーイベントが必要です。`quit_on_ctrl_c=False` でも未完の貼り付けを破棄して終了し、`app.termination_signal` は `None` のままです。時間がかかる貼り付けでも Ctrl+C を常にデータとして受け取る場合は、既定の設定を使います。
- POSIX では `SIGTERM` または `SIGHUP` を受けると `run()` が通常どおり戻ります。`app.termination_signal` は最初に処理した終了シグナルの番号で、受信していなければ `None` です。`SIGWINCH` は、コールバックの実行中に端末が元のサイズに戻っても、画面全体の再描画を要求します。`SIGINT` のハンドラは変わりません。
- 同梱のネイティブライブラリは、Python に処理を戻す前に端末と通知用のハンドルを書き込みます。この境界で `KeyboardInterrupt` が発生しても `App` は端末を復旧できます。`tidal_app_open_into` を持たない旧ライブラリでは、起動中の一瞬だけ復旧に必要なハンドルを受け取れない場合があります。
- `"cli"` は Python のシグナル通知用ファイル記述子を利用します。同梱のライブラリでは専用のパイプを通して、端末への書き込みが詰まったときにも終了通知を受け取れます。専用スレッドは不要です。通知先を別のライブラリが使用している場合は起動を中止します。Windows では既存のシグナル処理を変えません。
- POSIX の `handle_signals=True` は通知先を変更せず、同じハンドラを登録します。シグナルの処理は Python に制御が戻ってからなので、端末への書き込み中は終了までに時間がかかる場合があります。
- どちらも上記の 3 つのシグナルについて Python のハンドラや既定・無視の設定を一時的に置き換え、起動失敗時や例外発生時にも復元します。元のハンドラは呼び出しません。Python の `signal.signal()` によってシステムコールの再開設定が変わる場合があります。Python が識別できないネイティブハンドラがあると起動できません。
- 組み込みや asyncio では既定のまま使ってください。POSIX のワーカースレッドや実行中の asyncio ループ内で有効にすると `RuntimeError` が発生します。ジョブ制御は行いません。実行中のコールバックが終了するまで待ちます。強制停止、`SIGKILL`、端末の切断時には復元できないことがあります。

### 別スレッドから UI に通知する

ワーカーは **`with app:` に入ってから** 起動します。別スレッドから呼べるのは `app.notify()` と `app.stop()` だけです。まず容量に上限のあるキューに結果を入れ、次に `app.notify()` を呼びます。`app.run(draw, on_event, on_wake=receive)` とすると、フォーカスがない間も UI スレッドで同期関数 `receive()` が呼ばれます。最初の描画より先に呼ばれることもあります。戻り値は `on_event` と同じです。

- 複数の通知が 1 回にまとまることがあります。キューが空なら待たずに戻り、1 回に取り出す件数に上限を設けます。処理しきれなければもう一度 `app.notify()` を呼びます。
- 戻り値の `True` は通知の送信成功を表します。受信前に終了することもあります。開始前、停止要求後、実行終了後は `False` です。送信失敗時は `OSError`、`on_wake` を指定せずに通知を受け取ると `RuntimeError` が発生します。
- どの終了経路でも、生成処理を中止し、キューへの書き込み待ちを解除して、ワーカーの終了を待ちます。次回は新しい `App` を使います。

### asyncio でデータを受け取る

端末で `python3 bindings/python/async_dashboard.py` を実行し、**q** または **Esc** で終了します。パイプではディスク使用状況を 1 回だけ出力します。[この例](../bindings/python/async_dashboard.py) は asyncio のイベントループで `await run_async(build, readings, interrupt_paste=True)` を呼びます。

`App` または `run_async` に `interrupt_paste=True` を渡すと、シグナルハンドラーを変更せずに貼り付け中断の操作を有効にできます。貼り付け中に 500 ミリ秒以上入力が途切れた後、Ctrl+C だけを押すと `quit_on_ctrl_c=False` でも終了します。遅い貼り付けの内容をすべて保持したい場合は既定のままにします。このオプションには同梱のネイティブライブラリが必要です。`handle_signals="cli"` では自動で有効になります。

- 端末を開く前に、UI 専用スレッドで `build(resources)` が呼ばれます。ウィジェットはこの中で `field = resources.enter_context(Field())` のように作成します。起動に失敗しても、引数の `ExitStack` が同じスレッドで後始末をします。戻り値は `AsyncUI(draw, on_event, on_update=receive)` です。コールバックはすべて同期関数にします。`App` のオプションは `run_async` に渡し、`tick_ms` は `AsyncUI(..., on_tick=tick)` と組み合わせます。`handle_signals` は無効のままにします。
- 端末が開くと、呼び出し側のループが非同期イテラブルから 1 件ずつ取り出し、`receive(item)` が戻ってから次を要求します。変更されない値を渡してください。戻り値は `on_event` と同じです。フォーカスが外れていても値は順に届きます。再描画は 1 回にまとまることがあります。データが尽きても操作は続けられます。キー操作だけならイテラブルと `on_update` を両方省略できます。
- 終了時は未処理の値が破棄されることがあります。生成タスクをキャンセルし、イテレーターに `aclose()` があれば完了を待ちます。`run_async` のタスクをキャンセルすると、端末の入力待ちを解除して復元を待ち、`CancelledError` を送出します。起動時やコールバック、データ生成時の例外はキャンセルよりも優先し、後始末の後に呼び出し側に伝えます。コールバックは短くし、生成側はキャンセルに応じるようにします。端末への書き込みが止まっていると終了が遅れることがあります。

### ホバーとセル内の位置を取得する

`App(mouse=True)` はクリック、ドラッグ、スクロールをセル単位で扱います。`hover=True` を加えるとボタンを押していない移動（`kind="move"`、`button="none"`）も受け取れます。より細かい座標を取得するには、ホバーとは独立に `mouse_pixels="auto"` を指定します。どちらも `mouse=True` が必要で、既定では無効です。次の例を対話型の端末で実行するとポインターの位置が表示されます。

```python
from tidal import Action, App, KeyEvent, MouseEvent

label = "Move the pointer"

def draw(ui):
    ui.clear()
    ui.text(0, 0, f"q quit   {label}")

def on_event(event):
    global label
    if event == KeyEvent("char", "q"):
        return Action.QUIT
    if isinstance(event, MouseEvent):
        x, y = event.position
        source = "pixel" if event.pixel else "cell"
        label = f"{x:.2f}, {y:.2f}  ({source} center)"
        return Action.REDRAW

with App(mouse=True, hover=True, mouse_pixels="auto") as app:
    app.run(draw, on_event)
```

- `MouseEvent.x` と `y` は従来どおり 0 始まりの整数セル座標です。`event.position` は報告されたピクセルの中心、ピクセル情報がない場合はセルの中心を小数のセル座標で返します。ボタンを離した位置が画面外の場合もあります。ドラッグは終了し、クリックとして扱う前に範囲内か確認してください。
- `event.pixel` がある場合は、0 始まりの絶対ピクセル座標と実測したセルの大きさを持つ不変の `MousePixel(x, y, cell_w, cell_h)` です。イベントはコールバック終了後も保持できます。`Decoder` と `TestScreen.feed` は端末の寸法を取得しないため `pixel` は `None` です。`screen.send(MouseEvent("none", "move", 2, 3, pixel=MousePixel(19, 53, 8, 16)))` でピクセル単位のホバーを試せます。
- `mouse_pixels="off"` は端末に問い合わせません。Linux と macOS の `"auto"` は `TERM=xterm-kitty` かつ `KITTY_WINDOW_ID` が空でないローカルの Kitty に限定し、SSH、端末マルチプレクサ、制御端末の使用時は問い合わせません。座標の起点が分かる場合のみ `"zero_based"` または `"one_based"` を指定できます。いずれもセルの縦横が整数ピクセルで端末の確認応答が得られた場合に限り有効です。それ以外はセル座標を使います。Windows はセル単位のホバーに対応します。旧版ライブラリではピクセル座標を要求してもセル単位のままで、ホバーを要求すると `NotImplementedError` が発生します。

### 端末の画像表示を有効にする

`App()` の既定値は `images="cells"` です。対応端末で高解像度の画像を表示するには、`with App(images="auto") as app:` を使い、`draw` の中で `image.draw_to(ui, ...)` または `ui.draw_rgb(...)` を呼びます。対話型プレビューの既定は auto です。次のコマンドでセル表示と比較できます。

```sh
python3 bindings/python/preview.py -i --images=auto
python3 bindings/python/preview.py -i --images=cells
```

- 標準入力か標準出力をリダイレクトした場合、`preview.py -i` は制御端末を使ってセル表示します。
- auto は環境変数からローカルの Kitty または Ghostty を判定します。端末への問い合わせは行いません。SSH、端末マルチプレクサ、空でない `NO_COLOR`、インライン表示、制御端末の利用時や、画像表示機能がない旧版のアプリ用ライブラリではセル表示に切り替えます。
- `images="kitty"` または `--images=kitty` は Kitty Graphics 対応を確認した端末でのみ指定してください。標準入出力を使う全画面表示が必要です。モノクロ画面や `mode="mono"` を指定した画像では常にセルを使います。
- 再描画のたびに画像を含む画面全体を描きます。高解像度で表示できるのは 8 枚までです。上限を超えた分はセルで描きます。
- 画像の後にメニューを描きます。転送画像の幅と高さがそれぞれ表示領域の列数と行数で割り切れ、見える部分を 16 個以内の矩形に分けられれば、[高解像度表示](PANES.md)を維持できます。条件を満たさない部分表示にはセルを使います。メニューだけが動くときは、キャッシュした RGB タイルを再送せずに配置を更新できます。
- プレビューにはそのフレームの描画先を表示します。**m** を押すと画像表示時はピクセルとモノクロの 2 通り、セル表示時は四分割、上下分割、モノクロの 3 通りを順に切り替えます。モノクロ端末では **m** は表示されません。
- 描画に必要なデータは呼び出し中にコピーします。次の描画から外れた画像は自動で削除し、終了時に残りの画像を消します。同梱のライブラリでは、`ui.snapshot()` と `ui.snapshot_svg()` は画像をセル表示で記録し、送信待ちの画像や ANSI 差分をそのまま残します。`ui.render()` はそのフレームの画像をセル表示に切り替えます。対話中の表示は `App` に任せてください。

### 生成する画像の大きさを決める

描画の直前に `ui.measure_image(x=0, y=0, width=None, height=None)` を呼びます。`draw_rgb` と同じセル領域を画面の範囲内に切り取り、空なら `None` を返します。計測にはコアライブラリだけが必要です。フレーム間で `PixelSurface` を再利用し、**raster_width** と **raster_height** に合わせてサイズを変更します。

`Canvas` でも `pane.measure_image()`、`pane.draw_rgb(...)`、`image.draw_to(pane)` を利用できます。座標の原点はビューの左上です。描画先をビューの表示範囲に切り取ってから、その領域に元画像を合わせます。描画のたびにビューを作り直してください。

```python
from tidal import PixelSurface, Tidal

with PixelSurface(1, 1) as chart:
    def draw(ui):
        ui.clear()
        ui.text(0, 0, "Backup  67%")
        pane = (0, 1, ui.width, ui.height - 1)
        target = ui.measure_image(*pane)
        if target is None:
            return
        w, h = target.raster_width, target.raster_height
        if (chart.width, chart.height) != (w, h):
            chart.resize(w, h)
        chart.clear(0x10243A)
        chart.rect(0, 0, w * 0.67, h, 0x6BEBD2)
        chart.draw_to(ui, *pane, fit="stretch")

    with Tidal(24, 3, mode="mono") as ui:
        draw(ui)
        print(ui.snapshot())
```

`ImageMetrics` の `width` と `height` は描画先のピクセル数です。`kind` で算出方法が分かります。

- `"measured"` は端末から取得したピクセル数を使います。
- `"estimated"` はピクセル表示の 1 セルを 8 × 16 ピクセルと見積もります。
- `"cells"` はセル表示で、端末なしのテストやモノクロ表示も含みます。描画先は 1 セル 8 × 16 ピクセル、推奨する画像は 1 セル 4 × 8 サンプルを基準にします。

推奨サイズは各辺 4096 ピクセル以内、合計 1,048,576 ピクセル以内です。描画先はこれより大きい場合があります。計測はフレームを変更せず、画像の配置枠も予約しません。複雑な重なり、モノクロ画像、メモリ不足などでセル表示になることがあります。この機能がない旧版ライブラリでは `NotImplementedError` が発生します。

## 候補を絞り込み、下書きを編集する

端末で [snippets.py](../bindings/python/snippets.py) を実行します。文字を入力して候補を絞り込み、矢印キーまたはクリックで選んで **Enter** でカーソル位置に挿入します。**Tab** で入力先を切り替え、**Ctrl+S** で端末を復元してから下書きを出力します。**Esc** でキャンセルします。ファイルへの保存や外部への送信はありません。標準入力か標準出力をリダイレクトした場合、既定ではプレーンテキストのプレビューを UTF-8 で出力します。`-i` を付けると端末で編集し、確定した下書きだけを UTF-8 で標準出力に書き込みます。キャンセル時の出力はありません。

**配布済みの v2.0.0** では、入力を拒否された後に F2 で警告を解除することはできません。Ctrl+S で変更前の下書きが出力されることがあります。入力をやり直して本文を確認してから出力してください。

**このチェックアウト**では、画面を 48 列 × 6 行以上に広げてから入力や出力を行ってください。サイズ変更の案内が出ている間は、編集操作と Ctrl+S は無効です。上限の 65,536 バイトに近づくと、IME などからまとめて届いた文字の一部しか入らない場合があります。警告が出たら下書きを確認し、Backspace または Delete で修正するか、表示中の内容を残す場合は F2 を押します。警告が消えてから Ctrl+S で出力します。端末が開始と終了を通知する貼り付けは一括で処理します。

```sh
python3 bindings/python/snippets.py
python3 bindings/python/snippets.py --theme light
python3 bindings/python/snippets.py --snapshot --filter 日本
python3 bindings/python/snippets.py -i --filter 日本 > draft.txt
```

Windows のコマンドプロンプトでは SDK のルートで次のコマンドを実行し、**Enter**、**Ctrl+S** の順に押します。端末で操作しながら、`draft.txt` には日本語の本文だけを保存できます。リダイレクト先のファイルはエディタが起動する前に作成され、既存の内容は消去されます。

```bat
.venv\Scripts\python.exe bindings\python\snippets.py -i --filter 日本 > draft.txt
```

ネイティブの部品は `with` で管理します。`control.draw(ui, x, y, width, height)` は画面上の絶対セル座標を使います。領域を省略すると画面全体に描きます。配色は `theme=Theme(accent=0x66D9CF)` のように変更できます。入力はフォーカスのある部品の `control.handle(event)` に渡します。画面と部品は同じスレッドで、同じ共有ライブラリを使ってください。

| 部品 | 使い方 |
| --- | --- |
| `Picker(labels)` | 最大 131,072 件、区切りを含め 16 MiB 以内の候補をコピーします。`count` は一致した件数、`selected` は元の配列の 0 始まりの位置です。同じラベルも区別できます。該当なしは `None` です。 |
| [`MultiPicker(labels)`](CHOOSE.ja.md) | F2 でチェックを切り替え、Ctrl+T で検索結果をまとめて選びます。`Choice.CHOSEN` で `checked` を読むと、非表示の項目も含む元の位置が入力順に並びます。`selected` はカーソル位置です。 |
| `CommandPalette(commands)` | `Command("開く", shortcut="Ctrl+O", aliases=("load",))` のように登録します。`disabled` に理由を指定すると検索はできますが選択を確定できません。最大 8,192 件、別名は合計 65,536 件、全体で 1 MiB 以内です。 |
| `TextArea(text="", max_bytes=65536, wrap=None)` | 複数行の編集、選択、取り消しに対応します。`text` への代入は履歴を初期化します。`insert(value)` は選択範囲を 1 回の操作で置き換えます。`state.row` は論理行番号、`state.column` は表示セル単位の列番号で、どちらも 0 始まりです。`state.selection_start` から `state.selection_end` の直前までが UTF-8 のバイト単位の選択範囲です。 |
| `VirtualList(length)` | 1 行 1 件で、元のデータを保持しません。`rows.draw(ui, lambda i: f"Job {i}")` は表示する行だけのラベルを要求します。`rows.visible` は Python の range、`rows.handle(event)` は選択が動いたかどうかを返します。並べ替えや件数変更の後は `set_length(n)` を呼んで再描画します。 |

検索部品では `Choice.CHOSEN` を確認してから `selected` に対応する処理を実行します。検索語は UTF-8 で 1,024 バイト以内です。`Choice.REJECTED` の場合は再描画し、検索語の編集、選択の移動、初期化のいずれかを行ってから確定します。`TextArea.handle` の戻り値は `Edit.EDITED`、`MOVED`、`IGNORED`、`REJECTED` です。途中で切れた貼り付けや拒否された編集は文書を変更しません。文書の上限は 1 MiB です。入力先ではない Picker や TextArea には描画時に `focused=False` を渡します。

**このチェックアウト**の Python モジュールと共有ライブラリでは、`system = DesignSystem()` を検索欄と本文で共有できます。`Field` は `query.draw(ui, 0, 0, system=system)` で先頭の 1 行だけに、`TextArea` は `notes.draw(ui, 0, 1, system=system, disabled=True)` で次の行から描画します。どちらにも `PartPatch("field", ...)` が適用されます。`theme=` と `system=` は併用できません。`disabled=True` は表示だけを無効にするため、アプリ側でも対応する `Region` を無効にし、`handle` を呼ばないでください。v2.0.0 の共有ライブラリでは従来の描画が使え、`system=` や `disabled=True` を指定すると `NotImplementedError` が発生します。

### Enter で何が確定するかをボタンに表示する

`Picker` と `MultiPicker` の描画後に、読み取り専用の `can_confirm` でボタンの有効・無効を、`confirmation` で表示する文言を決められます。どちらも**このチェックアウト**の Python モジュールと共有ライブラリが必要です。共有ライブラリが v2.0.0 の場合、従来の描画や入力は使えますが、どちらのプロパティを読んでも `NotImplementedError` が発生します。

次の例では絞り込み後に Kyoto だけが見えます。Tokyo のチェックが残っているため、Enter で確定するのは Tokyo です。

```python
from tidal import Choice, KeyEvent, MultiPicker, PasteEvent, PickConfirmation, Tidal

with Tidal(36, 6) as ui, MultiPicker(["Tokyo", "Kyoto"]) as stops:
    stops.set_checked(0)
    stops.handle(PasteEvent(b"Kyoto"))
    stops.draw(ui, height=5)
    assert stops.selected == 1
    state: PickConfirmation = stops.confirmation
    enabled: bool = stops.can_confirm
    label = "Apply checks" if state is PickConfirmation.CHECKED else "Apply row"
    ui.button(0, 5, 18, 1, label, disabled=not enabled)
    if enabled and stops.handle(KeyEvent("enter")) is Choice.CHOSEN:
        assert stops.checked == (0,)
```

プロパティを読んでもチェックや選択は変わりません。`PickConfirmation` のうち、Enter で確定できるのは次の 2 通りです。

- `CURRENT` はカーソルのある行を確定します。`MultiPicker` でチェックが 1 件もない場合、Enter でその行にチェックが付きます。
- `CHECKED` はチェックした全項目を確定します。絞り込みで全件が隠れた場合も同じです。

`STALE` なら再描画してから読み直します。`TOO_SMALL` や `UNREADABLE` なら描画領域を広げるか、読めるラベルを用意します。`NO_MATCHES` なら検索語を変えるか、見直し中なら F2 でチェックを戻します。`PENDING_PASTE` なら貼り付けの完了を待ち、`REJECTED` なら検索語の編集、選択の移動、初期化のいずれかを行います。

判定は読み取った時点で修飾キーなしの Enter を渡した場合のものです。フォーカス、無効状態、入力値の検証はアプリ側で管理し、`handle` が `Choice.CHOSEN` を返したときだけ結果を反映します。

組み込みの `MultiPicker` では、既定でアプリが F3 を使えます。`pick_many` と同じ見直しを提供するには、描画前に `picker.set_review_enabled(True)` を呼び、F3 を `handle` に渡します。画面を切り替えた後は、再描画してから確定してください。`picker.reviewing` が真の間、`count` は F2 で外した行も含む一覧の行数、`checked_count` は確定時に返す件数です。`picker.set_review_enabled(False)` で検索に戻り、アプリ側で F3 を使えるようになります。旧ライブラリでは `reviewing` は偽で、設定メソッドは `NotImplementedError` を送出します。

### 狭い領域に合わせて下書きを折り返す

描画前に `height_for_width` で必要な高さを求めます。次の例では下矢印キーで表示上の 2 行目にある「blue」の先頭に移動します。文書は 1 行のままです。

```python
from tidal import KeyEvent, TextArea, Tidal

with TextArea("one blue", wrap="word") as editor, Tidal(6, 4) as ui:
    height = editor.height_for_width(ui.width, max_rows=ui.height)
    assert height == 2
    editor.move_to(0, 0)
    editor.draw(ui, height=height)
    editor.handle(KeyEvent("down"))
    assert (editor.state.row, editor.state.column) == (0, 4)
    editor.wrap = None
    assert editor.height_for_width(ui.width) == 1
    assert editor.text == "one blue"
```

- 既定の `None` は横スクロールです。`"glyph"` は書記素の境界で、`"word"` は半角スペースやタブの直後を優先し、収まらないときは書記素の境界で折り返します。空白、タブ、改行はそのまま残ります。`editor.wrap` を変更しても選択範囲、取り消し履歴、リビジョンを保持します。`text` への代入後も折り返し設定は変わりません。
- `height_for_width(width, max_rows=None)` は表示位置を変えずに、指定した上限まで行数を数えます。幅は 0～8,192 セルです。幅または上限が 0 の場合は 0 行です。カーソル用に 1 セル必要なため、英字 6 文字を幅 3 で折り返すと 3 行になります。
- 設定や幅を変更したら、マウス入力を処理する前に再描画します。上下矢印と Page Up、Page Down は直前の描画で決まった表示行を移動します。Home、End、`move_to`、`state` では論理行を使い、選択範囲は UTF-8 バイト単位のままです。`find` の `wrap` 引数は検索だけに適用されます。
- 折り返しに未対応の旧ライブラリでも既定のエディタは使えます。新しい機能を呼び出すと `NotImplementedError` が発生します。

### 1 行の入力欄で更新される一覧を検索する

レコードは Python 側に保持し、ラベルだけを `FilterIndex` にまとめます。ネイティブ関数を 1 回呼び出して検索範囲のラベルを走査します。`FieldResult.EDITED` を受け取ったら検索し直し、元の行番号を使って `VirtualList` に表示します。

```python
from tidal import Field, FieldResult, FilterIndex, PasteEvent, Tidal, VirtualList, find

jobs = [(10, "Build"), (21, "Deploy · 東京"), (32, "Deploy · 大阪")]
index = FilterIndex(label for job_id, label in jobs)
rows = VirtualList(len(index))
with Field() as query, Tidal(24, 3) as ui:
    result = query.handle(PasteEvent("deploy · 東".encode()))
    if result is FieldResult.EDITED:
        hits = index.filter(query.text)
        rows.set_length(len(hits))
        query.draw(ui, placeholder="Search jobs")
        rows.draw(ui, lambda i: jobs[hits[i]][1], y=1, focused=False)
        choice = rows.activation_index
        if choice is not None and not query.state.rejected:
            job_id, label = jobs[hits[choice]]
            assert job_id == 21
            hit = find(label, query.text)
            assert hit is not None
            start, end = hit
            assert label.encode()[start:end].decode() == "Deploy · 東"
```

カーソルの表示には `rows.selected`、確定には `rows.activation_index` を使います。一覧を隠すときも高さ 0 で `draw` を呼びます。表示領域がない場合や、絞り込み直後に古い行をクリックした場合は、次に描画が成功するまで確定できません。キーボードだけなら、検索語と下矢印と Enter がまとめて届いても操作できます。フォーカスを一覧に移した後も `query.state.rejected` を確認してください。[フォーカス移動を含む実装例](../bindings/python/README.md)もあります。

- `Field(text="", max_bytes=512)` の容量は 1〜65,536 バイトです。1 行だけ描画し、空欄時の案内は `placeholder` に指定します。貼り付けは `PasteEvent` を分割せず、フォーカス中の入力欄へ渡します。`insert(value)` は選択範囲を一括で置き換え、`text` への代入は値全体を置き換えます。`state.cursor`、`state.selection_start`、`state.selection_end` は UTF-8 のバイト位置です。
- Enter で `FieldResult.SUBMITTED` を受け取ったときだけ確定します。貼り付けの途中切れ、容量超過、不正な UTF-8、タブや改行を含む端末の制御文字、書字方向を上書きする制御文字は拒否され、元の値が残ります。編集の拒否は `REJECTED`、代入の失敗は `ValueError` です。`state.rejected` が真の間は警告を表示してください。編集か代入に成功するか、Esc（`CANCELLED`）を押すまで Enter は無効です。カーソル移動は `MOVED`、上下キーなど入力欄で処理しないイベントは `IGNORED` になるので一覧へ渡せます。
- `index.filter(query)` は一致した元の行番号（0 始まり）を独立した `array('I')` で返します。同じラベルも元の順序で残り、空の検索語なら全件一致します。`len(index)` は全件数で、`append(label)` は新しい行番号を返します。並べ替えや置き換えの後は `rebuild(labels)`、バッファを解放するには `clear()` を使います。作成したスレッドで使用し、`close()` は不要です。
- 検索には `str` と `bytes` が使えます。検索語は正しい UTF-8 で 512 バイト以内です。ラベルに NUL や改行を含められ、不正なバイトをまたいだ一致はありません。`find` のラベルまたはインデックス全体の上限は 64 MiB、件数は最大 1,048,576 行です。`find` は最初の一致のバイト範囲（終端を含まない）または `None` を返します。Unicode 17.0.0 の単純ケースフォールディングにより `Kſ` と `ks`、`σ` と `ς` は一致します。`ß` と `ss` は区別し、正規化は行いません。

### ストリームに追加された行だけを検索する

検索語が変わらなければ、追加前の行数を記録しておき、新しい一致だけを前回の結果に追加します。`first` で指定した行から検索し、それより前のラベルやオフセットは読み直しません。`first=len(index)` なら検索対象は 0 件です。検索語を変更したりインデックスを作り直したりした場合は、`index.filter(term)` で全件を検索し直して結果を置き換えます。

```python
from array import array
from tidal import FilterIndex

index = FilterIndex(["Build", "Deploy · 東京"])
term = "deploy"
hits = index.filter(term)

first = len(index)
for label in ["Build", "Deploy · 大阪", "Deploy · 福岡"]:
    index.append(label)
hits.extend(index.filter(term, first=first))
assert list(hits) == [1, 3, 4]

rows = array("I", [0, 0])
total = index.filter_into(term, rows)
assert total == 3 and list(rows) == [1, 3]
```

先頭の数件だけを表示する場合は、`filter_into(term, rows, first=0)` に `array('I')` を渡して使い回せます。戻り値は検索範囲内の一致総数です。書き込まれなかった要素には前の値が残るため、`rows[:min(total, len(rows))]` だけを参照します。空の配列を渡せば件数だけを取得できます。旧版のネイティブライブラリでも全件検索は使えますが、`first` が 0 以外の場合は `NotImplementedError` が発生します。

### 大きな表を描画してセルを範囲選択する

`DataGrid` が列幅、スクロール、選択を管理し、レコードはアプリが保持します。次の例では末尾 2 行の最後の 2 列を選択します。100 万行あっても、5 行の画面では見出し 1 行と本文 4 行で、**`cell` の呼び出しは 16 回**です。

```python
from tidal import Attr, DataGrid, KeyEvent, Tidal

def cell(row, column):
    if column == 0:
        return str(row + 1)
    if column == 1:
        return ("東京", "Paris")[row % 2]
    if column == 2:
        return "Retry" if row % 5 == 0 else "Done"
    return str(row % 60)

with DataGrid(1_000_000, [8, 12, 16, 10], frozen=1) as grid, Tidal(50, 5) as ui:
    grid.select(999998, 2)
    grid.select(999999, 3, extend=True)
    frame = grid.draw(ui, ["Job", "City", "Stage", "Seconds"], cell,
                      alignments=["right", "left", "left", "right"])
    assert frame.rows == range(999996, 1000000)
    assert grid.state.selection == (range(999998, 1000000), range(2, 4))
    active = ui.cell_at(frame.spans[-1].x, 4)
    assert active is not None and active.attrs & Attr.REVERSE
    effect = grid.handle(KeyEvent("enter"))
    assert (effect.kind, effect.row, effect.column) == ("activate", 999999, 3)
    print(ui.snapshot())
```

スナップショットは文字だけを返します。フォーカスのある表では現在のセルを反転表示します。反転は `cell_at()` で確認できます。

この例では **Enter** を受け取ったときに現在のセルが見えていれば、そのセルのそばに詳細を表示します。同じソースからビルドしたライブラリでは、`grid.cursor_bounds` は最後に確定した配置で現在のセルが占める範囲を、表示領域に収めた絶対座標の `GridRect` で返します。端末への出力完了は確認しません。旧ライブラリでこのプロパティを読むと `NotImplementedError` になります。

```python
from tidal import DataGrid, KeyEvent, Tidal, place_popup

jobs = ["Build", "Unit tests", "Smoke tests"]
with DataGrid(len(jobs), [16]) as grid, Tidal(40, 6) as ui:
    grid.draw(ui, ["Job"], lambda row, column: jobs[row])
    effect = grid.handle(KeyEvent("enter"))
    anchor = grid.cursor_bounds
    if effect.kind == "activate" and anchor is not None:
        popup = place_popup(ui.bounds, anchor, 16, 1)
        if popup is not None:
            ui.text(popup.area.x, popup.area.y, "Job details", max_width=popup.area.width)
    print(ui.snapshot())
```

初回描画前でも移動キーと Enter をまとめて処理できます。未描画や画面外への移動でセルが見えない間は `None` です。描画後に `set_rows` でレコードを入れ替えた場合、キーで別のセルへ移動するか再描画すると Enter が有効になります。配置の開始後は、現在のセルが見える状態で `draw` または `grid.layout` のブロックが正常終了するまで Enter は無効です。描画失敗、非表示、画面のサイズ変更や終了でも座標は無効になり、再描画まで確定できません。

画面の一部に描くには `grid.draw(ui, headers, cell, x, y, width, height)` を使います。領域を省略すると画面全体に描きます。全列分の見出しと、必要に応じて各列の配置（`"left"`、`"center"`、`"right"`）を渡してください。画面に入る本文のセルだけを行ごとに左から順に処理し、現在の 0 始まりの行番号と列番号をコールバックに渡します。装飾のない `str` または UTF-8 の `bytes` を返してください。見出しを含めて表示するラベルの合計は 16 MiB までです。ネイティブ関数 1 回でまとめて描画します。拡張したバッファは再利用のため `close()` まで保持します。

- **選択**　`rows` が 0 でなければ `grid.state.row` と `column` が現在のセルです。`selection` は終端を含まない行と列の range の組です。空の表ならどちらも空です。キー入力はフォーカスのある表だけに渡し、非アクティブな表は `focused=False` で描きます。矢印キーで移動、Shift 併用で範囲選択、Ctrl+Home と Ctrl+End で左上と右下に移動します。Esc でドラッグを取り消すか範囲を解除します。マウスは領域外でボタンを離したときも画面の絶対座標で渡します。
- **応答**　`grid.handle(event).kind` を確認します。`"ignored"` は別のショートカットに回せます。`"handled"` は端に達して入力を消費した状態です。`"changed"` と `"resized"` は再描画します。Alt+左右キーや見出しの区切りのドラッグで幅が変わると、後者には `column` と新しい `width` が入ります。Enter で確定すると `"activate"` と対象セルが返ります。
- **並べ替え**　**s** キーまたは見出しのクリックで `"sort"` と `column`、`order`（`"ascending"`、`"descending"`）が返ります。レコードを並べ替え、件数が変わらなくても `grid.set_rows(len(records))` を呼び、その後で `grid.set_sort(effect.column, effect.order)` を呼んで再描画します。同じレコードを追うには固定 ID から新しい位置を調べて選択し直してください。`grid.set_sort()` で印を消します。次の描画が成功するまで以前のクリック位置は無効です。
- **寸法**　行数は 0〜4,294,967,295、列数は 1〜256 です。`grid.width(i)` と `grid.set_width(i, n)` は区切りを除いた 1〜8192 セルの列幅を扱います。`grid.freeze(n)` は先頭の列を固定します。幅が足りなければ現在のセルを優先し、1 行しかなければデータがある限り本文を表示します。

独自に描画するには `with grid.layout(ui, x, y, width, height) as frame:` を使います。`draw` と同じ絶対座標が得られます。`enumerate(frame.rows, frame.body.y)` で画面上の行と元の行番号を取り出し、`frame.spans` の各要素から列番号 `column`、左端 `x`、表示幅 `width`、区切り位置 `separator`（なければ `None`）を読み取ります。見出し、本文、スクロールバーとつまみは矩形として展開できます。正常終了したときだけマウス操作が有効になります。例外が発生しても独自の描画は画面に残ることがあります。表と画面は作成したスレッドで使い、描画中は表の変更、画面のサイズ変更や終了を避けてください。

### 部品の配色を選ぶ

`Theme()` は従来の標準色です。紺地に淡いオレンジのアクセントを使う `Theme.DUSK`、黒地に水色でフォーカスを示す `Theme.HIGH_CONTRAST_DARK`、白地に青を使う `Theme.HIGH_CONTRAST_LIGHT` を選べます。`snippets.py` に `--theme dusk`、`--theme dark`、`--theme light` のいずれかを付けて試せます。自分の画面を描くときは、画面を消去するときも部品と同じ背景色を使います。

```python
from tidal import Picker, Theme, Tidal

theme = Theme.HIGH_CONTRAST_LIGHT
with Tidal(20, 4, mode="indexed") as ui, Picker(["Build", "Test"]) as jobs:
    ui.clear(theme.bg)
    jobs.draw(ui, 0, 0, 20, 3, focused=False, theme=theme)
    ui.button(0, 3, 20, 1, "Run job", focused=True, theme=theme)
    frame = ui.render()
```

ボタンにキーボードフォーカスがある間、候補一覧の選択行には下線が付きます。モノクロでも下線と反転表示で選択とフォーカスを区別できます。`snapshot()` は文字だけを返すので、装飾は `render()` の出力で確認します。プリセットは変更できません。色を調整するときは `dataclasses.replace(Theme.DUSK, accent=0xFFDB91)` で新しい配色を作ります。

### 2 つの領域の大きさを調整する

仕切りごとに `Split` を 1 つ保持し、描画のたびに `layout((x, y, width, height), ...)` を呼びます。戻り値の `SplitLayout` にある 3 つの矩形は絶対座標で、そのまま描画に使えます。次の例では Shift+→ でジョブ一覧を 5 セル広げます。画面が狭くなるとログだけを表示し、広げると元の分割比に戻ります。

```python
from tidal import Action, KeyEvent, Picker, Split, TestScreen, TextArea

split = Split()
with Picker(["Build", "Test"]) as jobs, TextArea("Build passed") as log:
    def draw(ui):
        ui.clear()
        panes = split.layout((0, 0, ui.width, ui.height), min_first=8,
                             min_second=12, initial_percent=40, narrow="second")
        jobs.draw(ui, *panes.first, focused=False)
        ui.fill(*panes.divider, "│")
        log.draw(ui, *panes.second, focused=False)

    def update(event):
        was_dragging = split.dragging
        if split.handle(event, focused=True) or (was_dragging and not split.dragging):
            return Action.REDRAW

    with TestScreen(41, 4, draw, update) as screen:
        screen.send(KeyEvent("right", shift=True))
        assert split.position == 5250
        screen.resize(20, 4)
        assert screen.snapshot().startswith("Build passed")
```

- 既定は `axis="columns"`（左右）、両領域の最小幅は各 1 セル、`initial_percent=50`、`narrow="first"` です。上下に分けるときは `axis="rows"` を使います。最小幅または高さは 1〜8192 セル、初期比率は 1〜99％ です。矩形全体が 8192 × 8192 の範囲に収まるようにします。幅か高さが 0 なら入力は無効です。領域や設定の変更でドラッグは取り消されます。
- `focused=True` を渡すと分割方向の矢印キーで 1 セル、Shift 付きで 5 セル動かせます。Home と End で両端へ移動し、Enter で初期比率に戻します。`App(mouse=True)` では仕切りの外に移動しても絶対座標のマウスイベントを渡します。左ボタンでドラッグし、Esc で取り消し、中ボタンで初期比率に戻します。
- `handle` は処理したイベントに `True` を返します。キーボードフォーカスがなくても、フォーカス喪失と完結した `PasteEvent` は渡してください。どちらもドラッグを取り消して `False` を返すので、他の部品にも渡せます。ドラッグが取り消されたら、他の部品がそのイベントを無視しても再描画してください。
- `split.dragging` が偽になったら `split.position` を保存できます。仕切りを除いた最初の領域の割合を 1 万分の 1 単位で表します（1〜9999、5250 は 52.50％）。`Split(position)` または `split.position` への代入で復元し、0 で `initial_percent` に戻します。代入後は次のレイアウトまで入力が無効になります。`Split` に `close()` は不要です。

### フォーカス移動とダイアログの入力

各部品に重複しない正の整数 ID を割り当て、再描画後も同じ ID を使います。Tab で移動する順番と描画順をそろえて領域を登録します。画面からはみ出した部分は切り取り、無効な部品と空の領域は移動先から外します。`sync()` は現在のフォーカス ID、該当なしの場合は `None` を返します。ボタンは `ui.button(x, y, width, height, label, focused=...)` で描画できます。

```python
from tidal import Focus, KeyEvent, MouseEvent, Region, Tidal

with Focus(4) as focus, Tidal(40, 8) as ui:
    editor = Region(1, 0, 0, 40, 6, capture=True)
    clear = Region(2, 0, 7, 10, 1, capture=True)
    controls = [editor, clear]
    focus.sync(ui, controls)
    route = focus.route(KeyEvent("tab"))
    assert route.focused == clear.id
    ui.button(*clear.area, "Clear", focused=focus.current == clear.id)

    focus.route(MouseEvent("left", "press", 2, 7))
    assert focus.pressed == clear.id and focus.confirmed is None
    focus.route(MouseEvent("left", "release", 2, 7))
    assert focus.confirmed == clear.id

    focus.invalidate()
    repeat = focus.route(KeyEvent("enter"))
    assert repeat.consumed and repeat.target is None and focus.confirmed is None

    keep = Region(3, 5, 3, 12, 1, capture=True, modal=True)
    discard = Region(4, 20, 3, 12, 1, capture=True, modal=True)
    focus.sync(ui, [*controls, keep, discard], modal=True)
    assert focus.current == keep.id
    assert focus.bounds(editor.id) is None
    focus.sync(ui, controls)
    assert focus.current == clear.id
```

- 各フレームの描画前に `focus.sync(ui, regions, modal=...)` を呼びます。配置変更後は次の入力処理より前に再登録します。`Focus()` は既定 64 件、`capacity` で最大 1,024 件まで登録できます。不正な配置は拒否され、再登録に成功するまで入力を振り分けません。`focus.set(id)` はフォーカスを設定できたかどうかを返します。
- `route.target` があれば `route.consumed` が真でもその部品に元のイベントを渡します。共通ショートカットの処理前に `consumed` を確認します。Tab と Shift+Tab は現在の範囲内で移動します。
- 再描画しても同じ `Focus` と部品 ID を使い続けます。貼り付けの途中でフォーカスが移動したり、入力先が隠れたり、モーダルの範囲が切り替わったりすると、元の部品に戻っても `focus.route(event)` は `target=None, consumed=True` を返します。コールバックには完結したイベントが届きます。手動で作成した `PasteEvent` はその時点でフォーカスのある部品に届きます。
- 元のマウスイベントは絶対座標です。独自の部品には領域内に収めた相対座標 `route.x`、`route.y` と実際に領域内かどうかを表す `route.inside` が使えます。重なった領域では最後の登録が優先され、無効な部品の下にもクリックは届きません。`capture=True` で領域外までドラッグできます。エディタからフォーカスが移ったら `FocusEvent(False)` を渡してドラッグを終了します。
- ボタンには `capture=True` を指定し、`focus.route(event)` を 1 回呼びます。直後に `focus.confirmed == button.id` を確認してから実行します。次のイベントや `sync()`、`set()` より前に確認してください。修飾キーなしの Enter と Space はキャプチャなしでも使えます。左クリックは押し始めたボタンが最前面にある位置で離すと確定します。エディタの ID が返る場合もあるので、必ず目的のボタンの ID と比較します。
- `focus.pressed` が変わったら再描画します。押している間はボタンの ID、外にドラッグすると `None`、中に戻すと再び ID になります。フォーカスやキャプチャの喪失、キー入力、貼り付け、クリップ後の矩形の変更、押し始めた位置が覆われるといった場合はクリックを取り消します。サンプルでは押しているボタンを `*`、フォーカスを `>` で示します。
- `modal=True` を解除するまで入力はダイアログ内に限定されます。[snippets.py](../bindings/python/snippets.py) の **Clear** を選び、Tab で **Keep editing** と **Discard** を切り替えられます。Esc で下書きを残して Clear に戻ります。
- 開閉時や表示中の書類を入れ替えるときは `focus.invalidate()` で操作対象を無効にして再描画します。次の `sync` まで入力は消費され、ボタンの押下や貼り付けは引き継ぎません。フォーカスを戻すための ID は保持します。`route` より前に処理する共通ショートカットは別に制御します。OS に残っている入力は再描画後にも届くので、取り消せない操作は確定時に対象の ID と版を再確認してください。

### ツールチップを配置する

`App(mouse=True, hover=True)` でマウスの最新の座標 `(x, y)` を保存し、再描画を要求します。フォーカスを失ったら座標を消します。端末のサイズ変更に追従するため、描画のたびに基準位置とポインターの重なりを判定します。

```python
from tidal import Attr, Focus, Region, Tidal, place_popup

def draw(ui, focus, pointer):
    ui.clear()
    help_key = Region(1, max(0, ui.width - 3), ui.height - 1, 3, 1)
    focus.sync(ui, [help_key])
    ui.text(help_key.x, help_key.y, "[?]")
    if pointer and focus.hit(*pointer) == help_key.id:
        hint = "F5 で更新"
        width = ui.measure(hint)
        tip = place_popup((0, 0, ui.width, ui.height), help_key.area, width, 1)
        if tip and tip.area.width == width:
            ui.wrapped_text(*tip.area, hint, attrs=Attr.REVERSE)

with Focus() as focus, Tidal(16, 2) as ui:
    draw(ui, focus, (14, 1))
    assert "F5 で更新" in ui.snapshot()
```

`focus.hit(x, y)` は最前面の操作可能な ID、または `None` を返します。キャプチャ中も実際の座標を使い、モーダルの範囲を守ります。フォーカスは移りません。無効な部品の下には反応しません。

`place_popup(bounds, anchor, width, height)` はセルの絶対座標で指定した矩形から配置だけを計算します。戻り値は表示領域 `area` と実際の方向 `side` を持つ `Popup` で、表示できない場合は `None` です。方向は `side="below"`（既定）、`"above"`、`"right"`、`"left"`、位置合わせは `align="start"`、`"center"`、`"end"` です。間隔は `gap`（既定 0 セル）で指定します。既定の `policy="flip"` は反対側も、`"around"` は 4 方向、`"fixed"` は指定した方向だけを調べます。表示面積が最も広い向きを選び、同じなら指定方向を優先します。矩形の端点、寸法、間隔の範囲は 0～8192 です。

### 同じコールバックを端末なしで試す

`TestScreen` は作成時に描画し、端末や時計を使わずに動作します。実際の端末の `app.run` にも同じ `draw`、`on_event`、任意の `on_tick`、`on_wake` を渡せます。ワーカーからの通知を試すには、結果をキューに入れてテストスレッドで `screen.wake()` を呼びます。フォーカスがない間でも `on_wake()` を 1 回呼び、アクションを即座に反映して返します。

```python
from tidal import Action, Choice, KeyEvent, Picker, TestScreen

with Picker(["Tokyo", "京都", "大阪"]) as cities:
    def draw(ui):
        cities.draw(ui)

    def on_event(event):
        result = cities.handle(event)
        if result in (Choice.CHOSEN, Choice.CANCELLED):
            return Action.QUIT
        if result is not Choice.IGNORED:
            return Action.REDRAW

    with TestScreen(8, 2, draw, on_event) as scene:
        scene.feed("京".encode())
        scene.assert_snapshot("京      \n> 京都  ")
        assert cities.count == 1
        assert cities.selected == 1
        scene.send(KeyEvent("enter"))
        assert scene.done
```

`feed(bytes)` は VT デコーダを使い、分割されたキーや貼り付けの続きを次の呼び出しまで保持し、入力ごとに再描画をまとめます。単独の Esc は `timeout()` で確定し、イベントを直接渡す場合は `send(event)` を使います。

どの OS でも `TestScreen(60, 20, draw, on_event, inline_rows=3)` でインライン表示を試せます。初期化と `resize()` には端末の実寸を渡します。表示は 60 列 3 行で、`resize(60, 10)` では全体を再描画し、`resize(60, 2)` では 2 行に縮みます。`render()` は相対移動の ANSI 差分を返し、端末のカーソル位置に反映するのは先頭行の入力位置だけです。`mouse=True` は併用できず、`feed` と `send` からのマウス入力は無視されます。全画面（既定の `inline_rows=0`）では `mouse` の設定にかかわらず、テストから渡したマウス入力を受け取ります。

このチェックアウトの Python モジュールと共有ライブラリでは、`feed()` の 1 回が端末の 1 回の読み取りに相当します。全画面で左ボタンの押下を受信中にリサイズすると、そのクリックは無効になります。押下や遅れて届いた解放と同じ読み取りで、直後に続く通常の Enter も無視します。Ctrl+Enter や次の `feed(b"\r")` は有効です。インライン表示ではマウス報告を無視し、直後の Enter を渡します。

`focused_input=True` では、貼り付けの開始記号や本文の受信中にウィンドウのフォーカスが切り替わると、その貼り付けと、同じ読み取りで終端直後に続く通常の Enter を破棄します。背面で始まった貼り付けも対象です。Ctrl+Enter や次の読み取りの Enter は届きます。Windows の独立したフォーカス通知は、分割した入力の間に `screen.send(FocusEvent(False))` と `screen.send(FocusEvent(True))` を挟んで再現できます。

- `on_tick=update` を渡すと、最初の描画前に自動で 1 回更新するようになりました。既存のテストで初回更新のために `tick()` を呼んでいた場合は、その呼び出しを削除してください。`tick()` は **次の 1 回分** の更新を実行します。フォーカスがない間は `Action.IGNORE` を返します。
- フォーカスを失った後、入力をまとめて処理し終えた時点でフォーカスが戻っていれば、再描画前に 1 回更新します。フォーカス取得の通知が続いた場合、追加の更新は行わず画面全体を再描画します。更新が `Action.QUIT` を返すと `done` が真になり、その回は描画しません。
- `resize(width, height)` は画面を再描画します。`snapshot()` は行末の空白を残し、`assert_snapshot()` は不一致を行単位の差分で示します。`render()` は ANSI 差分を確定し、バイト列を返します。画面に変化がなければ通常は `b""` ですが、フォーカス取得などで画面全体の再出力が必要になった場合は例外です。

## 画像と文字を同じ画面に描く

[preview.py](../bindings/python/preview.py) は潮位のサンプルグラフを描きます。ファイル名を指定すると、代わりに PNG を読み込みます。既定ではプレーンテキストを出力します。カラー端末では `--ansi`、画像の保存には `--ppm` を使えます。

```sh
python3 bindings/python/preview.py
python3 bindings/python/preview.py chart.png --ansi
python3 bindings/python/preview.py --ppm > tide.ppm
```

`PixelSurface` はメモリ上の RGB 画像です。`draw_to()` でセルに変換してから、通常のテキストを重ねます。画像を閉じた後でも描画済みのセルは残ります。

```python
from tidal import PixelSurface, Tidal

with Tidal(40, 11) as ui:
    with PixelSurface(160, 80) as image:
        image.gradient(0, 0, 160, 80, 0x101935, 0x20658A)
        with image.clip(4, 4, 152, 72):
            image.line(0, 64, 132, 18, 0x7DEFD1, thickness=5)
            image.circle(132, 18, 9, 0xFFCD75)
        image.draw_to(ui, height=10)
    ui.text(0, 10, "水位")
    frame = ui.render()
    assert frame and ui.render() == b""
```

手元に RGB24 データがある場合は、セル用ライブラリだけで `ui.draw_rgb(data, src_width, src_height, x=0, y=0, width=None, height=None)` を使えます。データは上から行順に、各画素を RGB の 3 バイトで隙間なく並べます。入力は各辺 1〜8,192、合計 16,777,216 画素以内です。`image.draw_to(ui, ...)` は呼び出し中だけ画像を参照します。どちらも通常の差分描画に含まれます。

- 配置はセル単位です。幅と高さを省略すると画面の端まで使います。画面内に収まる領域を求めてから、`fit="contain"`（全体を表示し、余白を `background` で塗る。既定は黒）、`"cover"`（切り抜き）、`"stretch"`（引き伸ばし）で合わせます。
- 既定の `mode="quadrants"` はセルを 4 分割して近似します。`"half"` は上下 2 分割、`"mono"` は明度を ASCII 文字で表します。画面の色モードは描画前に選びます。モノクロ画面では常に明度表示です。
- `PixelSurface` は各辺 1〜8,192、合計 8,388,608 画素以内です。作成したスレッドで使い、`with` または `close()` で解放します。`clip()` は 32 段まで重ねられ、座標は常に画像左上が原点です。例外時も範囲を復元します。`resize()`、`write_rgb()`、`load_png()` はクリップの外で呼びます。
- 色は `0xRRGGBB`、`alpha` は 0〜255 です。`pixel`、`rect`、`border`、`gradient`、`shadow`、`glass`、`circle`、`glow`、`line` を組み合わせられます。`text` と `measure` は送り幅を画素単位で返します。文字列は UTF-8 で 4,096 バイト以内、`size` は 1〜256、`tracking` は −64〜64 です。外部で整形した文字は `mask(data, width, height, x, y, color)` に画素ごとに 1 バイトの濃度を渡せます。
- `rgb()` は独立したバイト列を返します。`copy_rgb(output)` なら `bytearray(3 * width * height)` を再利用できます。`write_rgb(data)` は全画素を置き換えます。別の画像を拡大縮小して重ねるには `composite(source, x, y, width, height)`、RGB24 データには `composite_rgb(data, src_width, src_height, x, y, width, height)` を使います。
- `load_png(data, max_width=1280, max_height=960, background=0xFFFFFF)` は 8 ビット、非インターレースの静止 PNG を読み込みます。縦横比を保ち、必要な場合だけ縮小し、透過部分を背景色と合成して寸法を更新します。入力は 16 MiB、16,777,216 画素以内で各辺 8,192 以下です。`allow_tall=True` では入力の高さだけ 32,768 まで許可します。出力の上限には画像の寸法制限が適用されます。失敗時は元の画像が残ります。`PngError` の `status` を `PngStatus` と比較して原因を判定できます。
- `kitty(image_id, cols, rows)` と `remove_kitty(image_id)` は Kitty Graphics 用の独立したバイト列を返します。対応を確認済みの端末だけに送り、アプリが所有する重複しない 1〜4,294,967,295 の ID を使います。自動送信や端末の検出は行いません。

### PNG を保存する

`encode_png()` は独立した `bytes` を返します。この例では画像を閉じてからファイルに書き込みます。`"xb"` は新規作成用なので、未使用のファイル名を指定します。

```python
from tidal import PixelSurface

with PixelSurface(144, 32) as image:
    image.clear(0x101935)
    image.text(8, 6, "Backup  72%", 0x69E1E5, bold=True)
    png = image.encode_png()

with open("status.png", "xb") as output:
    output.write(png)
```

`clip()` の中でも画像全体を 8 ビット RGB の非インターレース PNG として可逆圧縮します。保存するのは画素だけです。大きな画像では `load_png()` と `load_png_exact()` の入力上限 16 MiB を超えることがあります。エンコーダーのない旧ライブラリでは `NotImplementedError` が発生します。

### ラベルを中央に置き、足りない文字を確認する

字形の範囲を使って左右の中央に配置し、ベースラインを上から 24 画素の位置にそろえます。「海」の字形がなければ英語のラベルを使います。まずはアトラスなしで試せます。

```python
from pathlib import Path
from tidal import PixelSurface

with PixelSurface(96, 32) as image:
    atlas = Path("labels.tka")
    if atlas.is_file():
        image.set_atlas(atlas.read_bytes())
    label = "海"
    m = image.metrics(label, size=16)
    if m.missing:
        label = "Sea"
        m = image.metrics(label, size=16)
    x = (image.width - m.left - m.right) / 2
    advance = image.text(x, 24 - m.baseline, label, size=16)
    assert advance == m.advance == image.measure(label, size=16)
```

「海」を含むフォントと Pillow を用意し、SDK のルートで `python3 src/fonts/coverage.py --font /path/to/font.otf --size 16 --chars "海" --out labels.tka` を実行します。同じディレクトリでもう一度例を実行してください。配布前にフォントの利用条件を確認します。Pillow が必要なのは生成時だけです。

- `metrics()` は変更不可の `TextMetrics` を返します。ベースラインと字形を囲む矩形の各辺（`left`、`top`、`right`、`bottom`）は描画原点からの距離です。矩形は送り幅を超える場合があり、空白だけなら各辺の値は 0 です。`fallback` はアトラスから補った文字数、`missing` は代替記号になった文字数です。
- `set_atlas(data)` は 16 MiB 以内の TKA1 データをその画像用にコピーします。内蔵フォントを優先し、指定サイズと一致するマスクを両ウェイトで使います。リサイズ後も有効です。不正なデータでは `ValueError` が発生し、既存のアトラスが残ります。`clear_atlas()` で内蔵フォントだけに戻ります。変更後は再描画します。
- 旧ライブラリでも `measure()` は内蔵フォントの送り幅を返します。新しいメソッドに必要な関数がなければ `NotImplementedError` が発生します。

### 複数の図形に同じグラデーションを使う

角丸の帯と線に同じグラデーションを使います。`spread="reflect"` により、画像の中央で色の変化が折り返します。

```python
from tidal import Gradient, GradientStop, PathCommand as P, PixelSurface, VectorPath

paint = Gradient((0, 0), (32, 0), [
    GradientStop(0, 0x224488), GradientStop(0.5, 0x46DCC9), GradientStop(1, 0xFFF2C2),
], spread="reflect")
with PixelSurface(64, 24) as image, VectorPath([P.move(0, 20), P.line(64, 12)]) as line:
    image.clear(0x101935)
    image.paint_rect(0, 0, 64, 8, paint, radius=4)
    image.stroke_gradient(line, paint, width=3)
    assert image.color_at(12, 4) == paint.sample(12.5, 4.5)[0]
```

- `Gradient(start, end, stops)` は位置（0～1）の昇順に並んだ 2～16 個の色をコピーします。各 `GradientStop` に RGB 値と任意の `alpha`（既定 255）を指定します。同じ位置に複数の色を置くとそこで色が切り替わり、その位置では最後の色を使います。補間はアルファを乗じた OKLab で行います。
- `kind` は `"linear"`（既定）、`"radial"`（始点が中心、終点までが半径）、`"sweep"`（始点から終点の方向を基準に時計回りに 1 周）です。2 点は単精度浮動小数点で区別できる座標を指定します。`spread` は端の色を保つ `"pad"`、反復する `"repeat"`、折り返す `"reflect"` です。
- `sample(x, y)` は指定した位置の `(色, アルファ)` を返します。描画では各ピクセルの中心で色を求め、図形が占める割合と全体の `alpha`（0～255）を適用します。`fill_gradient(path, paint)` と `stroke_gradient(path, paint)` には単色描画と同じオプションを使えます。クリップやパスの変換でグラデーションの座標は変わりません。縦方向の 2 色の塗りには旧ライブラリでも `image.gradient(..., top, bottom)` を使えます。

### パスを再利用して描画と当たり判定を行う

ピンの輪郭を 1 回だけ作り、変換を変えて 2 か所に描きます。画像上のピクセル座標で、ピンの内部、中央の穴、先端の線を判定します。

```python
import math
from tidal import PathCommand as P, PixelSurface, Transform, VectorPath

pin = [
    P.move(0, 12), P.cubic(-2, 9, -6, 5, -6, 0),
    P.quadratic(-6, -6, 0, -6), P.quadratic(6, -6, 6, 0),
    P.cubic(6, 5, 2, 9, 0, 12), P.close(),
    P.arc(0, 0, 2, 2, 0, math.tau), P.close(),
]
with VectorPath(pin) as path, PixelSurface(72, 36) as image:
    image.clear(0x172330)
    for x in (18, 54):
        t = Transform().scale(1.25).translate(x, 15)
        image.fill_path(path, 0x64CED3, transform=t, alpha=210)
        image.stroke_path(path, 0xFFDF97, transform=t, width=2)
        assert path.contains(x, 22, transform=t)
        assert not path.contains(x, 15, transform=t)
        assert path.contains_stroke(x, 30, transform=t, width=2)
    rgb = image.rgb()
```

- パスの先頭や `P.close()` の後は `P.move` または `P.arc` で輪郭を開始し、`line`、`quadratic`、`cubic` で線を追加します。曲線は制御点、終点の順に指定します。塗りつぶしでは開いた輪郭も閉じます。線の端と継ぎ目は丸くなります。既定の `FillRule.EVEN_ODD` では内側の輪郭が穴になります。巻き数で判定するには塗りつぶしと `contains` の両方に `rule=FillRule.NON_ZERO` を指定します。
- `P.arc(cx, cy, rx, ry, start, sweep)` は正の半径を指定して楕円弧を描きます。角度は右向きを 0 とし、時計回りを正とするラジアン単位です。どちらの向きにも 1 周まで指定できます。輪郭の途中では弧の始点まで直線でつなぎます。`sweep=0` なら始点への移動か接続だけを行います。
- `Transform()` は恒等変換です。`scale`、`rotate(ラジアン)`、`translate`、`then(other)` を呼んだ順に適用します。線幅は変換後も同じピクセル数（0 より大きく 16,384 以下）です。当たり判定はクリップ、アンチエイリアス、不透明度の影響を受けません。
- `VectorPath(commands, tolerance=0.2)` には 1～1,024 個の命令を渡せます。曲線を折れ線に変換した後の頂点数は最大 1,024 個です。拡大時の精度を上げるには許容誤差（パス座標で 0.001～4,096）を小さくします。座標、変換後の点、行列の係数は絶対値が 1,048,576 以下の有限値にします。
- パスと画像には同じ画像用ライブラリを使い、作成したスレッドで操作します。パスは頂点を保持するので、画像をリサイズしたり閉じたりしても再利用できます。`with` または `path.close()` で解放します。パスに未対応の旧版では作成時に `NotImplementedError` が発生します。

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

独自の入力ループでは `for event in decoder.iter_feed(data):` で 1 件ずつ `focus.route(event)` に渡し、最後まで処理してからデコーダを再利用します。同じ入力に Tab と貼り付けが続けて含まれていても、`App` や `TestScreen` と同じくフォーカス移動後に貼り付けが始まります。`feed()` はリスト全体を先にデコードするため、その後に Tab でフォーカスを移すと貼り付けは破棄されます。

貼り付けは端末の bracketed paste が有効なときに識別できます。保持するバイト数は既定 65,536、最大 1,048,576 です。超過時は `truncated` が真になり、終端までの超過分を捨てます。`data` は元のバイト列、`text` は不正な UTF-8 を置換した文字列です。入力は信頼せず、表示には `ui.text` を使ってください。貼り付けの区切りは送信元を保証しません。

## ソースツリーで試す

Zig 0.14.1 を使い、リポジトリのルートで共有ライブラリをビルドしてデモを実行します。`tools/new.py` でこのビルドを使うには `--prefix zig-out` を指定します。

```sh
zig build native pixels -Doptimize=ReleaseSafe
python3 bindings/python/demo.py
```

## 配布物を再作成する

```sh
python3 bindings/python/build_wheels.py --prefix dist
python3 bindings/python/test_tidal.py
```

最初のコマンドは Python 標準ライブラリだけで各プラットフォームの共有ライブラリを wheel に収めます。2 番目はソースの Python バインディングをテストし、`dist/` より手元の `zig-out` を優先します。入力は各 dist 配下のセル用と画像用の共有ライブラリです。Inter のライセンスも同梱します。`--target linux-x64` のように対象を選択できます。出力先を変更する場合は `--out-dir` を使用します。ビルド補助スクリプトはリモートへの送信や公開を行いません。
