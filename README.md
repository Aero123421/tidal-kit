# Tidal Kit

**テキスト、画像、アニメーションをひとつの端末画面に描ける Zig 製の UI ライブラリです。** 画面の変化したセルだけを更新します。Zig では標準ライブラリだけで動作し、JavaScript からは同じ描画エンジンを WebAssembly 経由で使えます。

[English](README.en.md) · [v1.2.0 をダウンロード](https://github.com/Aero123421/tidal-kit/releases/download/v1.2.0/TidalKit-1.2.0.zip) · [API](docs/API.md) · [サンプル](examples/) · [MIT](LICENSE)

![Tidal Kit の Gallery を端末で表示した画面](docs/gallery.png)

## まずは動かしてみる

- **ブラウザで見る** — [配布 ZIP](https://github.com/Aero123421/tidal-kit/releases/download/v1.2.0/TidalKit-1.2.0.zip) を展開し、`TidalSession.html` を開いて「再生」を押します。会話、コード差分、スクリーンショットをオフラインで追えます。
- **端末で操作する** — Node.js 20 以降で、プロジェクト直下から `node examples/session.mjs` を実行します。上下キーで選択、Enter で開閉、Q で終了します。
- **Zig でビルドする** — Zig 0.14.1 で `zig build gallery -Doptimize=ReleaseSafe` を実行すると、ウィジェットを操作できます。

実行ファイル、npm パッケージ、Python wheel は配布 ZIP の `dist/` に入っています。Git で取得したソースと GitHub が自動生成するソースアーカイブには含まれません。

## 自分のプロダクトに組み込む

[導入手順](docs/ADOPTION.md) · [既存プロジェクトの移行](docs/MIGRATION.md) · [独自のビュー](docs/TREE.md) · [画像履歴の固定](docs/CAPTURES.md) · [長文処理の比較](docs/STREAM.md)

端末アプリの一部に履歴と画像を置く例です。Node.js 20 以降と npm を使い、展開したディレクトリで実行します。生成されたアプリとテストは単独で動きます。

```sh
node bindings/js/cli.js init notebook --embed
cd notebook
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start -- ../examples/review/desktop.png ../examples/review/mobile.png
```

矢印で画像を選び、`:` でメモを書いて Enter、Q で終了すると画像の SHA-256 とメモが端末に出ます。ホスト側の処理は `main.js`、画面は `review.js`、キー入力とリサイズのテストは `review.test.js` に分けています。

Zig では [単独のソース版](https://github.com/Aero123421/tidal-kit/releases/download/v1.2.0/tidal-1.2.0.tar.gz) を利用できます。Zig 0.14.1 で `starter` に移動して `zig build run -Doptimize=ReleaseSafe` を実行すると最小の対話アプリが起動します。

## セッションを操作する

上下で項目を選び、Enter で開閉、`/` で検索、End で追従、Z で画像に集中、T で明暗を切り替え、Q で終了します。`:` で入力したメモはその場限りです。手元のエージェントをつなぐには [JSONL の形式と組み込み方](docs/SESSION.md) を参照してください。

[Markdown と diff](docs/MARKDOWN.md) · [日本語の行編集](docs/LINE-EDITOR.md) · [Kitty](docs/KITTY-JS.md) · [SIXEL](docs/SIXEL.md) · [配布版を手元で検証](docs/HOST-CHECK.md)

## エージェントの作業を見る

Node.js 20 以降の端末で、ZIP を展開した tidal-kit ディレクトリから実行します。セットアップは不要です。

```sh
node examples/review.mjs --compare
```

Tidal Proof を PC とスマートフォンの幅で表示した画像と、作業ログを並べます。左右キーで表示を固定、Z で拡大、C で比較を切り替え、F で最新に追従、Q で終了します。128 列 × 32 行以上がおすすめです。

画面に `Cell preview` と出た場合は、文字セルで近似した表示です。細い線やボタン名の確認には `node examples/review.mjs --html review.html` を実行して、出力をブラウザで開いてください。元の PNG を並べて拡大できます。サーバーは不要です。

自分のログを表示するには `node bindings/js/cli.js review --events run.jsonl first.png second.png` を使います。例えば `{"agent":"Browser","text":"モバイルを確認","image":2}` を 1 行追記すると、2 枚目を読み直します。[組み込み例と上限](docs/ATTACHMENTS.md) には Node の ImageDeck と Zig の PNG 読み込みの使い方をまとめています。

## 描画とアニメーションを試す

![Tidal Studio の描画例](docs/studio.jpg)

ZIP を展開して [TidalStudio.html](TidalStudio.html) をブラウザで開くと、3つの作品をオフラインで操作できます。1〜3 で切り替え、A で光を調整、H で操作部を隠し、S で PNG を保存します。[操作一覧と動画の作り方](docs/STUDIO.md) もあります。文字セルの描画と Node.js のコード例は [TidalKit.html](TidalKit.html) で試せます。

| 環境 | 起動コマンド |
| --- | --- |
| Linux x86-64 / arm64、macOS Apple Silicon | `sh demo.sh studio` |
| Windows x64、PowerShell | `.\dist\windows-x64\bin\studio.exe` |
| Zig 0.14.1 | `zig build studio -Doptimize=ReleaseSafe` |
| Node.js 20 以上 | `node bindings/js/demo.js` |

ローカルの Kitty / Ghostty を示す環境変数があればピクセル表示を選び、ほかの端末では文字で描きます。ピクセル起動時は M で両方を往復できます。文字表示を指定するには `sh demo.sh studio --cells`、転送量を抑えるには `sh demo.sh studio --eco` を使います。

Linux x86-64 上で検証し、Linux arm64 は QEMU で一部を実行しました。macOS arm64 と Windows x64 向けにはクロスビルドしたプレビューを同梱しています。対象範囲は [検証記録](docs/VERIFICATION.md) にまとめました。

Gallery では `t` で湖の色を変更、`2` で曲線の動きを比較、`3` でフォーム、`4` で Markdown とコード、`5` → `End` で100万行目に移動します。`?` がヘルプ、`q` が終了です。端末の設定と各OSで確認した範囲は [対応環境](docs/PLATFORMS.md) にあります。

### 同梱アプリ

| コマンド | できること |
| --- | --- |
| `sh demo.sh studio` | [Studio](docs/STUDIO.md) で光、流れ、山並み、ぼかし、速度を操作 |
| `sh demo.sh hybrid` | [Paper Tide](docs/HYBRID.md) でヨットを動かし、状態を維持して表示を切り替え |
| `sh demo.sh gallery` | [Gallery](docs/GALLERY.md) で画面部品とアニメーションを操作 |
| `sh demo.sh demo` | 夕焼けの海、立体曲線、文字入力を Tab で切り替え |
| `sh demo.sh editor notes.txt` | [Editor](docs/EDITOR.md) で UTF-8 ファイルを編集。Ctrl+F で検索、Ctrl+S で保存、Ctrl+Q で終了 |
| `sh demo.sh monitor` | [Monitor](docs/MONITOR.md) で実際のCPUとメモリ使用量を表示。Tab でコア別に切り替え |
| `sh demo.sh momus` | [Momus](docs/MOMUS.md) で4役のサンプルを再生。末尾に JSONL のパスを付ければ実データを追跡 |

Windows では `gallery.exe` を同じフォルダの `editor.exe` などに置き換えます。[ローカル推論サーバーと連携する例](docs/LOCAL_AGENTS.md) はオプションです。通常のデモには外部接続もモデルも不要です。

## 独自の表現を作る

- **レイヤー**　[RGB24、ぼかし、影、グラデーション](docs/RASTER.md) と [ベクターパス、塗り、変換、当たり判定](docs/VECTOR.md) を組み合わせます。
- **文字**　[比例幅フォントと日本語用マスク](docs/TYPEFACE.md) が使えます。通常の TUI の文字は端末のフォントで描画します。
- **操作**　[ハイブリッド表示](docs/HYBRID.md) の Group でクリック、フォーカス、ドラッグを扱います。[タイル差分出力](docs/PRESENTER.md) は更新された領域を送ります。
- **外部アプリ**　[JS / TypeScript・C のピクセル API](docs/PIXELS.md) は文字用ライブラリと別に読み込めます。React・Solid・Python・Go・Rust の同梱ラッパーは文字 UI 用です。

## 組み込み先を選ぶ

| 対象 | 使い始める場所 |
| --- | --- |
| Zig | [独立プロジェクト](starter/) · [イベントループ](examples/hello.zig) · [描画と入力](docs/API.md) |
| JavaScript / TypeScript | [Wasm、ツリー、CLI](bindings/js/README.md) · [カウンター](examples/counter.mts) |
| React 19.2 | [JSX、Hooks、ヘッドレス描画](bindings/react/README.md) |
| Solid 1.9 | [Signal と Effect](bindings/solid/README.md) |
| Python 3.9+ | [OS別のwheel、ctypes、バッチ](docs/PYTHON.md) |
| C / C++ | [公開ヘッダー](include/tidal.h) · [C11 の実行例](tests/smoke.c) |
| Go | [cgo と外部モジュールからの利用](docs/GO.md) |
| Rust | [借用フレームと入力デコーダ](docs/RUST.md) |

### 自分のアプリを作る

ピクセルを使うアプリは `node bindings/js/cli.js init my-app --pixels` で作り、生成された main.js の paint 関数を編集します。下の手順と同じく npm install 後に npm start で起動できます。

Node.js と npm があれば、次のコマンドで100万行の仮想リストを持つアプリを作れます。コアは実行時の npm 依存がなく、生成先に必要なコードと Wasm が入ります。

```sh
node bindings/js/cli.js init my-app
cd my-app
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start
```

## JavaScript / TypeScript から使う

既存アプリでは `npm install /path/to/tidal-kit/dist/npm/tidal-kit-1.2.0.tgz` を実行します。ローカルパッケージに Wasm と型定義が入っており、追加の npm 依存はありません。例を .mjs として保存し、Node で実行します。

```js
import { runApp, box, text, progress } from "tidal-kit";

let level = 30;
await runApp({
  draw(ui) {
    ui.draw(box({ padding: 1, gap: 1 },
      text("音量  " + level + "%", { fg: 0x69e1e5 }),
      progress(level / 100),
      text("← →  調整     q  終了")));
  },
  onEvent(e, { stop }) {
    if (e.type !== "key") return;
    if (e.text === "q") stop();
    if (e.code === "right") level = Math.min(100, level + 5);
    if (e.code === "left") level = Math.max(0, level - 5);
  },
});
```

標準ではイベント時のみ再描画します。連続描画は fps を設定し、draw の第 2 引数から time と delta を受け取ります。ライブラリが端末を管理する間は console.log を避けてください。宣言的なレイアウトと座標描画を混ぜられます。[JS の詳細](bindings/js/README.md) と [型付きカウンター](examples/counter.mts) を参照してください。React を使うときだけ専用アダプターを追加します。OpenTUI とは別の API です。

## Zig から使う

[starter](starter/) は独立した Zig パッケージです。コピー先の build.zig.zon で .tidal の .path をこのディレクトリへの相対パスに設定します。ビルド設定は [starter/build.zig](starter/build.zig)、本体は [starter/main.zig](starter/main.zig) にあります。

- UI を一式使う場合は `ui.run(allocator, &model, options)` を呼びます。端末設定、サイズ監視、入力のまとめ処理、差分描画、通常終了時の復帰を担当します。
- 既存のループでは `var r = try ui.Renderer.init(allocator, cols, rows);` に続けて `defer r.deinit();` を置きます。`r.canvas()` に描き、`const stats = try r.present(writer);` で差分を出力します。外側のバッファの flush は呼び出し側が行います。
- テストや画像生成の中間処理では `ui.Grid` と `canvas.get(x,y)` だけでも動かせます。端末は不要です。

[機能と制約](docs/API.md) · [性能と測定条件](docs/PERFORMANCE.md) · [取り扱い上の注意](docs/SAFETY.md)

## Python / C から使う

Python は標準ライブラリの ctypes だけで動作します。bindings/python をモジュール検索パスに追加します。共有ライブラリは tidal.py の隣、zig-out/lib、対応機種の dist の順で検索します。明示する場合は Tidal の library 引数にパスを渡します。

```python
from tidal import Tidal

with Tidal(48, 6) as ui:
    ui.clear()
    ui.panel(0, 0, 48, 6)
    ui.text(2, 1, "進捗  72%")
    ui.progress(2, 3, 44, 0.72)
    frame = ui.render()   # 所有権のある bytes
    assert ui.render() == b""
```

[Python デモ](bindings/python/demo.py) は端末への書き出しを含みます。C / C++ や他の FFI からは [tidal.h](include/tidal.h) の ABI 1 と libtidal.so、libtidal.dylib、tidal.dll を利用できます。[C の実行例](tests/smoke.c) と [コンパイル例](tests/check.sh) も同梱しています。

## 開発と検証

ZIP を展開した場所で `python tools/verify.py --terminal` を実行すると、ホストに対応したバイナリ、画像、文字入力と端末復元を確認できます。Python 3.9 以降の標準ライブラリだけで動きます。[OS ごとの確認内容](docs/COMPATIBILITY.md) も参照してください。

```sh
zig build apps native wasm pixels studio-web -Doptimize=ReleaseSafe
zig build test test-apps --summary all
zig build test test-apps -Doptimize=ReleaseSafe --summary all
zig build bench -Doptimize=ReleaseSafe
sh tests/check.sh
```

`zig build docs` で検索できる API ドキュメントを生成し、`python3 -m http.server 8090 --bind 127.0.0.1 --directory zig-out/docs` でローカル表示できます。ほかのテストと配布物の作成手順は [開発ガイド](CONTRIBUTING.md) にあります。

- [フォーカス、モーダル、ポップオーバー](docs/SCENE.md)
- [ストリーム表示、構文強調、仮想リスト](docs/RICHTEXT.md)
- [RGB画像、Kitty、Sixel](docs/IMAGES.md)
- [性能と測定条件](docs/PERFORMANCE.md)
- [利用時の注意](docs/SAFETY.md) · [変更履歴](CHANGELOG.md) · [配布物の確認](docs/VERIFICATION.md)

## 開発に参加する

[開発ガイド](CONTRIBUTING.md) · [不具合の報告](https://github.com/Aero123421/tidal-kit/issues) · [セキュリティに関する連絡](SECURITY.md) · [変更履歴](CHANGELOG.md) · [第三者の著作権表示](NOTICE)
