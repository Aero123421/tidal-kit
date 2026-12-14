# Tidal Kit

**Zig、Rust、Go、C、Python、JavaScript、TypeScript** から使えるターミナル UI フレームワークです。1 行の進捗表示から、ズームできる地図とキーボード操作を組み合わせたアプリまで作れます。描画と入力を担うコアは Zig 製で、実行時に外部ライブラリを追加する必要はありません。

[English](README.md) · [最初のアプリを作る](docs/STARTERS.ja.md) · [ドキュメント一覧](docs/README.md) · [端末の対応範囲](docs/TERMINAL.md) · [2.0.0 公開前候補](docs/VERIFICATION.md) · [MIT](LICENSE)

<picture>
  <source media="(max-width: 700px)" srcset="docs/inspect-narrow.png">
  <img src="docs/inspect.png" alt="海岸沿いの赤い遊歩道が境界線をまたいで内陸へ移る。画面下には同じ座標の変更前後の色が並ぶ。">
</picture>

**遊歩道はどこで変わった？** 境界線をドラッグするか **← →** で動かします。**d** で[変わった部分](docs/inspect-difference.png)を浮かび上がらせ、**]** で次の変更に移動し、**+** で拡大できます。地図も座標と色の表示も[ヘルプ](docs/inspect-help.png)も、ひとつの端末の中で動いています。

**配布版ですぐ試す**　SDK を展開した `tidal-kit` ディレクトリで、Linux と macOS なら `sh demo.sh inspect`、Windows の PowerShell なら `.\demo.ps1 inspect` を実行します。終了は **q** です。`inspect` を `help` に替えると全 24 本の作例が表示されます。

**ソースから起動する**　[Zig 0.14.1](https://ziglang.org/download/) を使い、リポジトリのルートで [Inspect](docs/INSPECT.ja.md) を起動できます。[新旧の地図](examples/inspect_map.zig)は手元で描きます。

```sh
zig build inspect -Doptimize=ReleaseSafe
```

対応するローカル端末では[画像ペイン](docs/PANES.ja.md)が Kitty graphics を使います。[文字セル版](docs/inspect-cells.png)と、[xterm で SIXEL を指定した場合](docs/inspect-sixel.png)も見比べてください。[掲載画像の再現手順](docs/TERMINAL-CAPTURES.md)には各アプリの操作と端末サイズを記載しています。

## 使いたい言語から始める

[スターター](docs/STARTERS.ja.md)からテスト付きのアプリを生成できます。既存のプロジェクトに組み込む場合は[言語別の API 比較](docs/API.md)から同じ操作の実装を見比べられます。ネイティブ版は [C ABI](include/tidal.h) を通して Zig コアを使います。JavaScript パッケージには WebAssembly を同梱しています。別の OS でビルドする前に[開発環境を確認](docs/DOCTOR.ja.md)できます。

| 言語 | 最初のアプリ | 次に読むもの |
| --- | --- | --- |
| [Zig 0.14.1](docs/EMBED.md) | [プロジェクトの確認](docs/STARTERS.ja.md#zig-でプロジェクトを確認するアプリを作る) | [型付きの部品](docs/COMPONENTS.md) · [Zig 0.17.1 アダプター](bindings/zig17/README.md) |
| [Rust 1.74 以降](docs/RUST.md) | [プロジェクトの選択](docs/STARTERS.ja.md#rust-または-go-で始める) | [画面の組み立て方](docs/RUST-COMPONENTS.md) |
| [Go 1.20 以降と cgo](docs/GO.md) | [プロジェクトの選択](docs/STARTERS.ja.md#rust-または-go-で始める) | [画面の組み立て方](docs/GO-COMPONENTS.md) |
| [C11](docs/C.ja.md) | [カウンター](docs/STARTERS.ja.md#c-または-python-で始める) | [印刷キュー](examples/queue.c) · [実行ループ](include/tidal_app.h) |
| [Python 3.9 以降](docs/PYTHON.md) | [下書きエディター](docs/STARTERS.ja.md#python-で下書きを編集する) | [非同期処理](bindings/python/async_dashboard.py) · [ラベルの計測](docs/LABELS.ja.md) |
| [JavaScript と Node.js 20 以降](bindings/js/README.ja.md) | [ファイル閲覧](docs/STARTERS.ja.md#javascript-または-typescript-で始める) | [セッションの確認](docs/AGENT-UI.md) · [React](bindings/react/README.ja.md) · [Solid](bindings/solid/README.ja.md) |
| [TypeScript](bindings/js/README.ja.md#typescript-でカラーピッカーを作る) | [色の選択](docs/STARTERS.ja.md#javascript-または-typescript-で始める) | [既存 CLI に入力欄を追加](bindings/js/README.ja.md#既存の-typescript-cli-に入力欄を追加する) |

**コンパイラーなしで試すには**、リポジトリのルートで Node.js 20 以降を使って次のどちらかを実行します。上は時間帯の選択、下は日英のマニュアル検索です。どちらもオフラインで動きます。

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

## グラフからデータを選ぶ

<picture>
  <source media="(max-width: 700px)" srcset="docs/plot-narrow.png">
  <img src="docs/plot.png" alt="3 つの黒体放射スペクトル。5,772 K の曲線がピークを迎える 502 nm 付近に縦のカーソルがある。">
</picture>

`zig build plot` でスペクトルを表示できます。**← →** で測定点を移動し、ドラッグで拡大します。**u** でひとつ戻り、**Enter** で表示範囲の行を選びます。[Plot](docs/PLOT.ja.md) は描画する点の数を抑えながら、値の読み取りとエクスポートには元のデータを使います。[文字セルでの表示](docs/plot-cells.png)も確認できます。

手元のデータを扱うときは、標準入出力をデータに使い、操作画面を端末に出せます。対話中の POSIX シェルで試してください。最初の例では 4 秒の値が欠けているので線が途切れます。

```sh
zig build apps -Doptimize=ReleaseSafe
printf 'seconds,ms\n0,6\n1,9\n4,\n10,85\n16,8\n' | zig-out/bin/plot --tty - | cat
printf '%s\n' London 東京 Lima | zig-out/bin/choose
printf 'abc' | zig-out/bin/meter --label Index --total 3 | wc -c
```

[Choose](docs/CHOOSE.ja.md) は選んだ行を返します。[Meter](docs/LIVE.ja.md) は進捗を標準エラー出力に表示し、標準入力の 3 バイトをそのまま `wc` に渡します。CI では [Inspect](docs/INSPECT.ja.md#ci-で判定する) で 2 枚の PNG の差を調べ、JSON と終了コードを受け取れます。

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
<summary>端末を開かずにプロジェクトの完了操作をテストする</summary>

このテストを `review/main.zig` の末尾に追加し、`review` の中で `zig build test` を実行します。

```zig
test "complete the invoice project" {
    var storage: Storage = undefined;
    var model = try init(&storage);
    var screen = try ui.testing.init(std.testing.allocator, &model, 84, 20, .{});
    defer screen.deinit();

    _ = screen.step(0);
    screen.feed("invoice\r");
    _ = screen.step(0);
    try screen.expectContains("Update project");

    screen.feed("\r");
    _ = screen.step(0);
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

Linux x86-64 版 Jobs の実行ファイルは約 207 KiB です。キャッシュを温めて 60 回起動したとき、擬似端末に最初の画面が届くまでの中央値は **2.23 ms** でした。[6 つのアプリの起動時間とメモリ使用量](docs/PERFORMANCE.md#起動時間とメモリ)を掲載しています。

ブラウザーで試すには、HTML の生ファイルをダウンロードして手元で開きます。[Horizon](TidalDemo.html) · [部品ギャラリー](TidalKit.html) · [Studio](TidalStudio.html) · [セッション閲覧](TidalSession.html)

## 配布の前に

**2.0.0 は未公開のリリース候補です。** 主な動作対象は Linux x86-64 です。Linux arm64、macOS 13 以降の arm64、Windows x64 はプレビューです。[OS ごとの検証範囲](docs/VALIDATION.md)と[端末の制約](docs/TERMINAL.md)を確認してください。ローカルビルドのバイナリは未署名です。

- [キーボードと配色](docs/ACCESSIBILITY.md)、[日本語入力](docs/IME.md)、[文字幅](docs/TEXT-WIDTH.md)、[狭い画面のレイアウト](docs/ARRANGE.ja.md)を確認する。
- [性能の測定結果](docs/PERFORMANCE.md)、[入力遅延](docs/TYPING.md)、[設計の考え方](docs/ECOSYSTEM.md)、[移行ガイド](docs/PORTING.md)を読む。
- [変更を提案する](CONTRIBUTING.md)前に `zig build test test-apps` を実行する。[AI 向けの実装ガイド](docs/AI.ja.md)・[スキル](skills/tidal-kit/SKILL.md)・[変更履歴](CHANGELOG.md)・[セキュリティ方針](SECURITY.md)

[MIT ライセンス](LICENSE) · [第三者の著作物](NOTICE)
