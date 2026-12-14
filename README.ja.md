# Tidal Kit

[English](README.md) · [v2.0.0 をダウンロード](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0.zip) · [オフラインガイド](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0-Guide.html) · [最初のアプリ](docs/STARTERS.ja.md) · [ドキュメント一覧](docs/README.md) · [端末の対応範囲](docs/PLATFORMS.md) · [MIT](LICENSE)

Tidal Kit は **Zig 製のターミナル UI フレームワーク**です。地図にメニューを重ねたり、グラフ上のカーソルをドラッグして測定値を読んだり、シェルのパイプラインに選択画面を組み込んだりできます。Zig コアの実行に外部ライブラリは不要です。

<picture>
  <source media="(max-width: 700px)" srcset="docs/inspect-narrow.png">
  <img src="docs/inspect.png" alt="海岸沿いの赤い遊歩道が境界線をまたいで内陸へ移る。画面下には同じ座標の変更前後の色が並ぶ。">
</picture>

**遊歩道のルートを変えると、16,735 ピクセルの色が変わりました。** [Inspect](docs/INSPECT.ja.md) は[新旧の地図](examples/inspect_map.zig)をメモリ上に描き、元の解像度で比較します。境界線をドラッグしてみてください。**d** で[差分を表示](docs/inspect-difference.png)し、**]** で次の変更箇所に移動します。**+** で拡大、**?** で[ヘルプ](docs/inspect-help.png)、**q** で終了です。

最下段は[カスタマイズできるキーガイド](docs/HINT_BARS.ja.md)です。ソース版では **d Changes** や **Space A/B** をクリックしても、地図にキーボードフォーカスが残ります。[57 列に縮めた画面](docs/inspect-narrow.png)でも Help と Quit は右端です。ほかの配置は手元で [TidalKit.html](TidalKit.html) を開いて試せます。以下の v2.0.0 配布版には従来のキーガイドが入っています。

## Inspect を起動する

[SDK 一式](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0.zip)にはビルド済みの作例が 24 本入っています。主な動作対象の **Linux x86-64** では空のディレクトリで次のコマンドを実行すると、SDK をダウンロードし、[SHA-256 チェックサム](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0.zip.sha256)を照合してから地図を開きます。

```sh
base=https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0
curl -fLO "$base/TidalKit-2.0.0.zip" &&
curl -fLO "$base/TidalKit-2.0.0.zip.sha256" &&
sha256sum -c TidalKit-2.0.0.zip.sha256 &&
unzip -q TidalKit-2.0.0.zip &&
cd tidal-kit &&
sh demo.sh inspect
```

作例の一覧は `sh demo.sh help` で表示できます。

Linux arm64、Apple シリコン搭載 Mac（macOS 13 以降）、Windows x64 は**プレビュー版**です。macOS では `sha256sum -c` を `shasum -a 256 -c` に置き換えます。Windows では ZIP を展開し、PowerShell で `tidal-kit` フォルダーに移って `.\demo.ps1 inspect` を実行します。バイナリは未署名です。[OS ごとの検証範囲](docs/VERIFICATION.md) · [検証結果（英語）](docs/VALIDATION.md)

**ソースから試す場合**は [Zig 0.14.1](https://ziglang.org/download/) を使い、リポジトリのルートで `zig build inspect -Doptimize=ReleaseSafe` を実行します。以下の作例を使うには、先に一度 `zig build apps -Doptimize=ReleaseSafe` を実行してください。

対応するローカル端末では[画像ペイン](docs/PANES.ja.md)が Kitty graphics を使います。[文字セル版](docs/inspect-cells.png)でも、[xterm で SIXEL を指定した場合](docs/inspect-sixel.png)でも、色を読み取るのは元画像のピクセルです。

<details>
<summary>小さな色の差を無視すると、何ピクセル残る？</summary>

SDK で次のコマンドを 1 行ずつ実行します。どちらも JSON を出力し、最初のコマンドは差分があるため終了コード 1 を返します。

```sh
sh demo.sh inspect --check --threshold 198
sh demo.sh inspect --check --threshold 199
```

RGB のどれか 1 成分でも差がしきい値を**超えた**ピクセルを数えます。198 なら 72 個、199 なら 0 個で、後者の終了コードは 0 です。末尾に `before.png after.png` を追加すると[手元のスクリーンショットを CI で比較](docs/INSPECT.ja.md#ci-で判定する)できます。

</details>

## 使いたい言語から始める

[スターター](docs/STARTERS.ja.md)からテスト付きのアプリを生成できます。既存のプロジェクトに組み込む場合は[言語別の API 比較](docs/API.md)から同じ操作の実装を見比べられます。ネイティブ版は [C ABI](include/tidal.h) を通して Zig コアを使います。JavaScript パッケージには WebAssembly を同梱しています。[開発環境の確認](docs/DOCTOR.ja.md)

| 言語 | 最初のアプリ | 次に読むもの |
| --- | --- | --- |
| [Zig 0.14.1](docs/EMBED.md) | [プロジェクトの確認](docs/STARTERS.ja.md#zig-でプロジェクトを確認するアプリを作る) | [型付きの部品](docs/COMPONENTS.md) · [Zig 0.17.1 アダプター](bindings/zig17/README.md) |
| [Rust 1.74 以降](docs/RUST.md) | [プロジェクトの選択](docs/STARTERS.ja.md#rust-または-go-で始める) | [画面の組み立て方](docs/RUST-COMPONENTS.md) |
| [Go 1.20 以降と cgo](docs/GO.md) | [プロジェクトの選択](docs/STARTERS.ja.md#rust-または-go-で始める) | [画面の組み立て方](docs/GO-COMPONENTS.md) |
| [C11](docs/C.ja.md) | [カウンター](docs/STARTERS.ja.md#c-または-python-で始める) | [印刷キュー](examples/queue.c) · [実行ループ](include/tidal_app.h) |
| [Python 3.9 以降](docs/PYTHON.md) | [下書きエディター](docs/STARTERS.ja.md#python-で下書きを編集する) | [非同期処理](bindings/python/async_dashboard.py) · [ラベルの計測](docs/LABELS.ja.md) |
| [JavaScript と Node.js 20 以降](bindings/js/README.ja.md) | [ファイル閲覧](docs/STARTERS.ja.md#javascript-または-typescript-で始める) | [セッションの確認](docs/AGENT-UI.md) · [React](bindings/react/README.ja.md) · [Solid](bindings/solid/README.ja.md) |
| [TypeScript](bindings/js/README.ja.md#typescript-でカラーピッカーを作る) | [色の選択](docs/STARTERS.ja.md#javascript-または-typescript-で始める) | [既存 CLI に入力欄を追加](bindings/js/README.ja.md#既存の-typescript-cli-に入力欄を追加する) |

**Node.js で試すには**、リポジトリのルートで Node.js 20 以降を使って次のどちらかを実行します。上は時間帯の選択、下は日英のマニュアル検索です。どちらもオフラインで動きます。

```sh
node examples/quiet-hours.mjs
node tools/help.mjs python pick_many
```

<table>
  <tr><th width="50%"><a href="docs/QUIET-HOURS.ja.md">JavaScript で通知を休む時間帯を選ぶ</a></th><th width="50%"><a href="docs/LABELS.ja.md">Python で翻訳後の表示幅を確かめる</a></th></tr>
  <tr>
    <td><img src="docs/quiet-hours.png" width="100%" alt="24 時間の文字盤で、22 時 30 分から翌朝 7 時 15 分までを選択した様子。"></td>
    <td><img src="docs/labels.png" width="100%" alt="760 ピクセルの境界が Shin-Osaka の k を横切り、右端の 78 ピクセルがはみ出している。"></td>
  </tr>
  <tr>
    <td>円弧の端を動かすか、<code>23:15-06:40</code> を貼り付けます。Enter で JSON が返ります。<a href="examples/quiet-hours/dial.mjs">文字盤の描き方</a></td>
    <td>境界を 1 ピクセルずつ動かせます。<b>f</b> で全駅が収まる幅に合わせます。日本語には<a href="docs/LABELS.ja.md#使う文字だけを追加する">手元で作った字形データ</a>を使っています。</td>
  </tr>
</table>

## ファイルを探し、その場で読む

<picture>
  <source media="(max-width: 700px)" srcset="docs/files-list.png">
  <img src="docs/files.png" alt="Kitty で動く Files。左で選んだ design.zig のソースが右に行番号付きで表示されている。">
</picture>

Zig 0.14.1 で、このリポジトリのルートから `zig build files -- src` を実行します。**/design** と入力してファイルを絞り込み、**Tab** で本文へ移動します。56 列では [一覧](docs/files-list.png) と [本文](docs/files-preview.png) を同じ場所で切り替えます。**Enter** で絶対パスを標準出力に返し、**Esc** で一つ前の状態に戻ります。

[Files](docs/FILES.ja.md) は左右のペインで [デザインシステム](docs/DESIGN.ja.md) を共有します。`zig build files -- --theme paper --density spacious src` で [明るい配色と広めの余白](docs/files-paper.png) に変えられます。アプリ側では見出しだけの変更、特定の領域へのテーマ適用、[本文の独自描画](examples/files_preview.zig) もできます。Files とこれらの Zig API は v2.0.0 公開後のソース版で利用できます。

## グラフからデータを選ぶ

<picture>
  <source media="(max-width: 700px)" srcset="docs/plot-narrow.png">
  <img src="docs/plot.png" alt="3 つの黒体放射スペクトル。5,772 K の曲線がピークを迎える 502 nm 付近に縦のカーソルがある。">
</picture>

`sh demo.sh plot` で[スペクトル](docs/PLOT.ja.md)を開き、**2** で 5,772 K の曲線を選んで **← →** で値を読みます。この倍率では頂上が平らに見えます。Plot は画面に合わせて描画する点を間引きますが、元の測定値はすべて保持します。[文字セルでの表示](docs/plot-cells.png)

最大値をとる波長を、同じデータの 3 列目から探してみましょう。

```sh
sh demo.sh plot --print | awk -F, '
  NR > 1 && $3 + 0 > peak { peak = $3; nm = $1 }
  END { print nm, peak }
'
```

結果は `502 99.99999850673777` です。左が波長（nm）、右が理論上の最大値を 100 としたときの放射輝度です。

次は対話中の POSIX シェルで測定値を渡します。グラフをドラッグして範囲を絞り、**Enter** を押すと見えている行と見出しだけが CSV で `cat` に届きます。1 行だけ選ぶときは **e** を押します。4 秒の値は空欄なので線が途切れます。

```sh
printf 'seconds,ms\n0,6\n1,9\n4,\n10,85\n16,8\n' | sh demo.sh plot --tty - | cat
printf '%s\n' London 東京 Lima | sh demo.sh choose
printf 'abc' | sh demo.sh meter --label Index --total 3 | wc -c
```

[Choose](docs/CHOOSE.ja.md) は選んだ 1 行を返します。[Meter](docs/LIVE.ja.md) は進捗を標準エラー出力に表示するので、`wc` が数えるのは入力の 3 バイトだけです。

## アプリを作ってテストする

[Projects](examples/projects.zig) は絞り込み、詳細表示、確認ダイアログを備えたスターターです。幅が 59 列になると、一覧の下に詳細が移ります。[絞り込みから完了までの操作](docs/tour.svg)も見られます。

```sh
zig build new -- review --template projects
(cd review && zig build test && zig build run -- --snapshot 60 17)
```

`review` の中で `zig build run` を実行します。`invoice` と入力し、**Enter** を 2 回押してください。[入力から表示までの流れ](docs/ARCHITECTURE.md)を追うと、`event` で状態を更新し、`draw` で表示する様子がわかります。[画面テスト](docs/TEST-SCREEN.md)では同じ処理にキー入力、クリック、サイズ変更を渡し、時間も自分で進められます。レイアウトの変更は [SVG に保存](docs/SNAPSHOTS.ja.md)して確認できます。

<details>
<summary>1 セルに 2 色を描く</summary>

[Coast](examples/coast.zig) は `▀` の上下で海を描きます。`c` が `ui.Canvas` のとき、次の 3 行で 160 × 36 の画面のセル `(80, 28)` に 2 色を置けます。

```zig
const pixels = ui.graphics.Pixels.half(c);
pixels.plot(80, 56, 0xffce6d);
pixels.plot(80, 57, 0x416a92);
```

`zig build coast` で起動し、**i** で[セルの中身](docs/coast-inspect.png)を調べられます。[再生を見る](docs/coast.svg)

</details>

<details>
<summary>チェックボックスとボタンを備えた Zig アプリを書く</summary>

リポジトリのルートで `zig build new -- build-view` を実行します。`build-view/main.zig` を以下のコードに置き換え、`build-view` の中で `zig build run` を実行してください。Enter でチェックを切り替え、Tab で Close に移動し、Esc で終了できます。

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { details, close });

const App = struct {
    view: V = .{},
    details: bool = false,

    pub fn event(self: *App, ev: ui.input.Event) ui.app.Action {
        const r = self.view.handle(self, ev);
        if (r.cancelled or r.activated == .close) return .quit;
        return r.action;
    }

    pub fn draw(self: *App, c: ui.Canvas, _: ui.app.Frame) void {
        self.view.draw(self, c, V.panel("Build", &.{
            V.checkbox(.details, "Show details"),
            V.text(if (self.details) "3 passed, 0 failed" else "Ready"),
            V.button(.close, "Close"),
        }));
    }
};

pub fn main() !void {
    var app = App{};
    try ui.run(std.heap.page_allocator, &app, .{
        .terminal = .{ .standalone = true, .focus = true, .mouse = true },
    });
}
```

</details>

<details>
<summary>確認ダイアログを開いたまま画面を狭めるテスト</summary>

画面幅を狭めた後も、2 回目の Enter で Invoice export を完了できるか確認します。このテストを `review/main.zig` の末尾に追加し、`review` の中で `zig build test` を実行します。

```zig
test "complete the invoice project" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 60, 17, .{});
    defer screen.deinit();

    _ = screen.step(0);
    screen.feed("invoice\r");
    _ = screen.step(0);
    try screen.expectContains("Mark complete?");

    try screen.resize(59, 17);
    _ = screen.step(0);
    try screen.expectContains("Mark complete?");
    screen.feed("\r");
    _ = screen.step(0);
    try screen.expectContains("Invoice export");
    try screen.expectContains("Complete  100%");
}
```

</details>

## 作例を試す

<picture>
  <source media="(max-width: 700px)" srcset="docs/contact-sheet-narrow.png">
  <img src="docs/contact-sheet.png" alt="Tidal 製の画像一覧に、地図、曲線エディター、色選択、処理時間のグラフ、日照時間の表、ログの 6 枚が並ぶ。">
</picture>

この[画像一覧](docs/TILES.ja.md)も Tidal 製です。裏で PNG を読み込み、画面の幅が変わっても選択を保持し、選んだファイルのパスを返します。[画面を再現する](docs/TERMINAL-CAPTURES.md)

| リポジトリから実行 | 試せる操作 |
| --- | --- |
| [`zig build easing`](docs/MOTION.ja.md) | ベジェ曲線の制御点をドラッグして CSS に書き出す。 |
| [`zig build palette`](docs/PALETTE.ja.md) | 256 色に減色した後のコントラストを調べる。 |
| [`zig build timings`](docs/TRACE.ja.md) | 遅いフレームを見つけ、前後の区間を選ぶ。 |
| [`zig build sheet`](docs/SHEET.ja.md) | 日照時間の表をキーボードで矩形選択する。 |
| [`zig build logs`](docs/LOGS.ja.md) | 複数のログからエラーを探し、仕切りを動かして前後を読む。 |
| [`zig build review -- --base HEAD~1 --map`](docs/GIT-REVIEW.md) | [変更の分布図](docs/git-review-map.svg)からファイルを開く。Git と 2 件以上のコミットが必要。 |
| [`zig build jobs`](docs/JOBS.md) | End で 10 万件の最後に移動する。行のラベルを作るのは表示範囲だけ。 |
| [`zig build demo`](docs/GRAPHICS.md#horizon) | 波を調べ、結び目を回し、Unicode 文字の中身を見る。 |

Linux x86-64 版 Jobs の実行ファイルは約 207 KiB です。キャッシュを温めて 60 回起動したとき、擬似端末に最初の画面が届くまでの中央値は **2.06 ms** でした。[6 つのアプリの起動時間とメモリ使用量](docs/PERFORMANCE.md#起動時間とメモリ)を掲載しています。

ブラウザーで試すには、HTML の生ファイルをダウンロードして手元で開きます。[Horizon](TidalDemo.html) · [部品ギャラリー](TidalKit.html) · [Studio](TidalStudio.html) · [セッション閲覧](TidalSession.html)

## 配布の前に

- [キーボードと配色](docs/ACCESSIBILITY.md)、[日本語入力](docs/IME.md)、[文字幅](docs/TEXT-WIDTH.md)、[狭い画面のレイアウト](docs/ARRANGE.ja.md)を確認する。
- [性能の測定結果](docs/PERFORMANCE.md)、[入力遅延](docs/TYPING.md)、[設計の考え方](docs/ECOSYSTEM.md)、[移行ガイド](docs/PORTING.md)を読む。
- [変更を提案する](CONTRIBUTING.ja.md)（[英語版](CONTRIBUTING.md)）前に `zig build test test-apps` を実行する。[AI 向けの実装ガイド](docs/AI.ja.md)・[スキル](skills/tidal-kit/SKILL.md)・[変更履歴](CHANGELOG.md)・[セキュリティ方針](SECURITY.md)

[MIT ライセンス](LICENSE) · [第三者の著作物](NOTICE)
