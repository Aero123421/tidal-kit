# Tidal Kit for Python

[English quick start and installation](../bindings/python/README.md) · [翻訳したラベルを計測し、PNG に保存する](LABELS.ja.md)

Python 3.9 以降向けの描画ライブラリです。標準ライブラリの ctypes から Zig の ABI 1 を呼び出します。`Tidal` 単体では端末への入出力は行いません。端末の設定、入力待ち、表示と復元をまとめて任せる場合は `App` を使います。

`ui.snapshot()` は画面の全文字を `str` で取得します。行の間は LF、末尾に改行は付きません。スタイルを含まず、次の `ui.render()` の差分は変化しません。

## アプリのひな形を作る

展開したフル SDK のルートで、`ctypes` が使える 64 ビット版 Python 3.9 以降を使います。Windows x64 では `python3` を `python` に読み替えてください。[環境を確認](DOCTOR.ja.md)してから、新しいディレクトリを指定します。テストとプレビューには端末も pip でのインストールも不要です。

```sh
python3 tools/doctor.py python --template snippets
python3 tools/new.py python my-notes --template snippets
cd my-notes
python3 -m unittest test_snippets
python3 snippets.py --snapshot
```

端末で `python3 snippets.py` を実行し、`meeting` と入力して Enter で議事録のひな形を挿入します。下書きを編集して Ctrl+S を押すと、端末を復元してから本文を出力します。Esc で取り消します。リダイレクト時は既定でプレビューを表示します。端末で編集して結果をファイルに保存するには `python3 snippets.py -i > draft.txt` を使います。

移動するときは、対象環境用の共有ライブラリ 2 個とライセンスを含む `tidal/` をスクリプトの隣に置きます。SDK のルートで `python3 tools/new.py python my-counter` を実行すると、Enter またはクリックで数える小さなアプリと `test_counter.py` が生成されます。

### 既存のアプリに組み込む

SDK のルートで `python3 tools/new.py python my-deps --library` を実行します。`from tidal import Tidal` で読み込めるよう、起動方法に合わせて `my-deps/tidal/` をフォルダごとコピーします。

| 起動方法 | `tidal/` の配置先 |
| --- | --- |
| `python3 report.py` | `report.py` と同じディレクトリ |
| `invoice/__main__.py` があるプロジェクトのルートで `python3 -m invoice` | `invoice/` と同じ階層のプロジェクトルート |

インストールして使う CLI には、コマンドと同じ環境に次の手順で wheel を導入します。

#