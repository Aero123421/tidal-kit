# Tidal Kit

[English](README.md) · [デモを試す](https://aero123421.github.io/tidal-kit/?lang=ja) · [インストール](docs/INSTALL.ja.md) · [SDK v2.1.0](https://github.com/Aero123421/tidal-kit/releases/tag/v2.1.0) · [言語別](#使いたい言語から始める) · [アプリを配布](docs/DISTRIBUTION.ja.md) · [Docs](docs/README.md)

Tidal Kit は **Zig 製のターミナル UI フレームワーク**です。パスを 1 件返すプロンプト、ログを横断検索するツール、ピクセル単位で画像を比較するアプリを Zig、Rust、Go、C、Python、JavaScript、TypeScript で作れます。

[SDK](docs/INSTALL.ja.md) を展開して `tidal-kit` で `sh demo.sh logs`、Windows では `.\demo.ps1 logs` を実行します。ソースから試す場合は [Zig 0.14.1](https://ziglang.org/download/) で `zig build logs` を実行します。**Ctrl+F** を押し、**S19** と入力して **Enter** を押してください。

<picture>
  <source media="(max-width: 700px)" srcset="docs/logs-compact.png">
  <img src="docs/logs.png" alt="選択中の 20 行目に、停留所 S19 が stops.txt にないと表示されている。">
</picture>

**時刻表のどこを直せばいい？** 20 行目に不足している停留所が出ています。[Logs](docs/LOGS.ja.md) を [36 列](docs/logs-compact.png)に縮めたら、**↓** を 1 回、**→** を 3 回押して、21 行目の[参照元と行番号](docs/logs-reference.png)を確認できます。**n** で次の一致へ進み、**Ctrl+C** で終了します。

[オフラインで試す](https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0/tidal-kit-site-2.1.0.tar.gz) · [アプリを作る](docs/PROJECT-CLI.ja.md) · [画像を比較する](#inspect-を起動する) · [狭い画面を設計する](docs/DESIGN.ja.md) · [端末なしでテストする](docs/TEST-SCREEN.md)

## 使いたい言語から始める

[テスト付きのひな形](docs/STARTERS.ja.md)から始められます。既存のプロジェクトに組み込む場合は[言語別の API 比較](docs/API.md)をご覧ください。Zig コアに外部ランタイムの依存はありません。ネイティブ版は [C ABI](include/tidal.h) を共有し、JavaScript と TypeScript は同梱の WebAssembly を使います。

| 言語 | 最初のアプリ |
| --- | --- |
| [Zig 0.14.1](docs/EMBED.md) | [プロジェクトの確認](docs/STARTERS.ja.md#zig-でプロジェクトを確認するアプリを作る) |
| [Rust 1.74 以降](docs/RUST.md) | [プロジェクトの選択](docs/STARTERS.ja.md#rust-または-go-で始める) |
| [Go 1.20 以降と cgo](docs/GO.md) | [プロジェクトの選択](docs/STARTERS.ja.md#rust-または-go-で始める) |
| [C11](docs/C.ja.md) | [カウンター](docs/STARTERS.ja.md#c-または-python-で始める) |
| [Python 3.9 以降](docs/PYTHON.md) | [下書きエディター](docs/STARTERS.ja.md#python-で下書きを編集する) |
| [JavaScript と Node.js 20 以降](bindings/js/README.ja.md) | [ファイル閲覧](docs/STARTERS.ja.md#javascript-または-typescript-で始める) |
| [TypeScript](bindings/js/README.ja.md#typescript-でカラーピッカーを作る) | [色の選択](docs/STARTERS.ja.md#typescript-のカラーピッカー) |

[開発環境の確認](docs/DOCTOR.ja.md) · [React](bindings/react/README.ja.md) · [Solid](bindings/solid/README.ja.md) · [Zig 0.17.1 アダプターの範囲](bindings/zig17/README.md)

**最初に試すなら**、[導入手順](docs/INSTALL.ja.md)から環境を選んでください。[ブラウザのデモ](https://aero123421.github.io/tidal-kit/?lang=ja)では、波形を動かしたり、新旧の地図をピクセルと文字セルで見比べたり、コードの差分を検索したりできます。[ローカルでの起動方法](docs/WEBSITE.md)も用意しています。

**ファイルを開けるアプリを作る。** v2.1.0 のフル SDK またはこのソースのルートで実行します。Python 3.9 以降、Node.js 20 以降、npm があれば、ネットワーク接続は不要です。Windows では `./tidal` を `python tidal` に置き換えます。

```sh
./tidal new js viewer
./tidal test viewer
./tidal inspect viewer --size 36 8
./tidal dev viewer --fit
```

`viewer/main.js` を編集して保存すると、端末の幅に合わせてプレビューが更新されます。**Ctrl+C** で止め、`./tidal run viewer -- README.md` で生成したプロジェクトの README を開きます。言語とテンプレートを選びながら新しく作る場合は `./tidal new my-app`、一覧を見るには `./tidal list` を使います。

**このビューアを誰かに渡すには**、`./tidal package viewer` を実行して、`viewer/dist/` にできる ZIP とチェックサムを渡します。Wasm と実行用モジュールが入っているので、受け取った人は Node.js 20 以降があれば、展開したフォルダで `node main.js` を実行できます。[他の言語での配布方法と既存アプリへの導入](docs/DISTRIBUTION.ja.md)も確認できます。

## 入力が終わってから提案を確認する

![日本語の見出しを変更する 2 件目の提案。入力が終わっても判断を保留できる。](docs/approvals-narrow.png)

[Node.js のレビュー画面](docs/APPROVALS.ja.md)で **→** を押すと 2 件目の提案に移ります。**D** で [ID 付きの確認画面](docs/approvals-confirm.png)を開き、**Esc** で取り消せます。画面は標準エラー出力に描き、確定した判断だけを JSON Lines で標準出力に返します。

[Python の Git レビュー](docs/GIT-REVIEW-STAGE.ja.md)も同じ流れです。変更をハンクごとに選び、選んだ差分を見直し、**Y** でその部分だけをステージします。

## Inspect を起動する

<picture>
  <source media="(max-width: 700px)" srcset="docs/inspect-narrow.png">
  <img src="docs/inspect.png" alt="海岸沿いの赤い遊歩道が境界線をまたいで内陸へ移る。画面下には同じ座標の変更前後の色が並ぶ。">
</picture>

**境界線をまたぐと、赤い遊歩道が内陸に移ります。** 線をドラッグして[新旧の地図](examples/inspect_map.zig)を見比べ、**d** で[色が変わった 16,735 ピクセル](docs/inspect-difference.png)を表示します。**]** で次の変更箇所へ移動し、**q** で終了します。[自分の PNG を CI で比較する](docs/INSPECT.ja.md#ci-で判定する)

この [Inspect](docs/INSPECT.ja.md) の画面は Kitty で撮影しました。[文字セル](docs/inspect-cells.png)や [xterm の SIXEL](docs/inspect-sixel.png) でも同じ座標から色を読み取れます。下の[キーガイド](docs/HINT_BARS.ja.md)は画面幅に応じて項目を絞ります。ソース版では **d Changes** をクリックして変更箇所を強調できます。そのまま矢印キーで隣のピクセルを調べられます。

- **ソース版**は [Zig 0.14.1](https://ziglang.org/download/) を使い、リポジトリのルートで `zig build inspect -Doptimize=ReleaseSafe` を実行します。
- **[フル SDK](https://github.com/Aero123421/tidal-kit/releases)** は展開後の `tidal-kit` で `sh demo.sh inspect` を実行します。PowerShell なら `.\demo.ps1 inspect` です。v2.1.0 には 26 本のアプリが含まれます。

主な対象は Linux x86-64 です。Linux arm64、Apple シリコン搭載の macOS 13 以降、Windows x64 は[プレビュー対応](docs/VALIDATION.md)です。バイナリは未署名です。

<details>
<summary>Linux x86-64 で v2.1.0 をダウンロード、検証、起動する</summary>

空のディレクトリで実行します。macOS では `sha256sum -c` を `shasum -a 256 -c` に置き換えてください。

```sh
base=https://github.com/Aero123421/tidal-kit/releases/download/v2.1.0
curl -fLO "$base/TidalKit-2.1.0.zip" &&
curl -fLO "$base/TidalKit-2.1.0.zip.sha256" &&
sha256sum -c TidalKit-2.1.0.zip.sha256 &&
unzip -q TidalKit-2.1.0.zip &&
cd tidal-kit &&
sh demo.sh inspect
```

</details>

以下の `sh demo.sh` は展開した SDK で使えます。ソース版では先に `zig build apps -Dapp=choose -Dapp=plot` で必要な 2 本だけをビルドします。`dist/` に SDK もある場合は、以降の `sh demo.sh` を `sh demo.sh --local` に置き換えてください。

小さな例なら、POSIX シェルのフォアグラウンドで [Choose](docs/CHOOSE.ja.md) に数行渡してみてください。**Enter** を押すと、選んだ 1 行だけが標準出力に届きます。

```sh
printf '%s\n' London 東京 Lima |
  sh demo.sh choose
```

## アプリを作ってテストする

新しいディレクトリに [Zig の案件レビューアプリ](examples/projects.zig)を生成します。テストを実行してから、60 列 × 17 行の画面をテキストで出力します。

```sh
zig build new -- review \
  --template projects && (
  cd review && zig build test &&
  zig build run -- --snapshot 60 17
)
```

<picture>
  <source media="(max-width: 700px)" srcset="docs/projects-compact.png">
  <img src="docs/projects.png" alt="案件一覧で Release notes を選択。レビューの進捗は 85% で、次の作業は新規インストール時の更新手順の確認。">
</picture>

`review` の中で `zig build run` を実行し、画面を [80 列](docs/projects.png)から [36 列](docs/projects-compact.png)まで縮めてみてください。60 列を切ると詳細が一覧の下に移ります。高さが 8 行になると、グラフが隠れ、次の作業は読める状態で残ります。

`invoice` と入力し、**Enter** を 2 回押して [Invoice export を完了](docs/tour.svg)にします。**Ctrl+Q** で終了です。[画面テスト](docs/TEST-SCREEN.md)では、キー入力、クリック、リサイズを実行時と同じ [`event` と `draw`](docs/ARCHITECTURE.md) に渡します。[SVG に保存](docs/SNAPSHOTS.ja.md)して見比べることもできます。

[幅の違う部品を折り返す](docs/FLOW.ja.md)、[検索語が残るようにラベルを詰める](docs/READABLE-LABELS.ja.md)、[キーとクリックを同じ操作に割り当てる](docs/SHORTCUTS.ja.md)といった調整ができます。[デザインガイド](docs/DESIGN.ja.md)では、配色と余白を変更し、狭い画面で重要な情報を残す方法を説明しています。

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
<summary>パス全体とファイル名だけの出力を切り替える小さな CLI を作る</summary>

ソース版のルートで `zig build new -- paths` を実行します。`paths/main.zig` を次のコードに置き換え、`paths` で `zig build run` を実行します。`notes/海辺.md` と入力し、**Tab**、**Enter** で **Name only** を選びます。もう一度 **Tab**、**Enter** を押すと `海辺.md` が出力されます。**Esc** で取り消すと何も出力しません。

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { path, short, print });

const App = struct {
    view: V = .{},
    path: ui.Field,
    short: bool = false,
    accepted: bool = false,

    fn result(self: *const App) []const u8 {
        const path = self.path.submission() orelse return "";
        return if (self.short) std.fs.path.basename(path) else path;
    }

    pub fn event(self: *App, ev: ui.input.Event) ui.app.Action {
        const r = self.view.handle(self, ev);
        if (r.activated == .print) {
            self.accepted = self.result().len != 0;
            if (!self.accepted) {
                _ = self.view.focusForEvent(ev, .path);
                return .redraw;
            }
        }
        if (r.cancelled or self.accepted) return .quit;
        return r.action;
    }

    pub fn draw(self: *App, c: ui.Canvas, _: ui.app.Frame) void {
        const value = self.result();
        const hint = if (self.path.submission() == null) "Edit to retry" else "Enter a file path";
        self.view.draw(self, c, V.panel("Print a path", &.{
            V.field(.path, "Path"),
            V.checkbox(.short, "Name only").onRelease(),
            V.text(if (value.len != 0) value else hint),
            V.button(.print, "Print").onRelease(),
        }));
    }
};

pub fn main() !void {
    var bytes: [2 * 512]u8 = undefined; // Value and paste buffer
    var app = App{ .path = ui.Field.init(&bytes) };
    try ui.run(std.heap.page_allocator, &app, .{
        .focused_input = true,
        .terminal = .{
            .standalone = true,
            .focus = true,
            .mouse = true,
            .controlling_tty = true,
        },
    });
    if (app.accepted) {
        const out = std.io.getStdOut();
        try ui.terminal.writeUtf8(out, app.result());
        try out.writeAll("\n");
    }
}
```

入力値と貼り付け用に 512 バイトずつ確保します。編集に失敗すると、次に編集するまで `submission()` が古い値の送信を防ぎます。画面とキー入力には制御端末を使うため、確定した結果をパイプに渡せます。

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

## ファイルを探して読む

<picture>
  <source media="(max-width: 700px)" srcset="docs/files-list.png">
  <img src="docs/files.png" alt="Kitty で動く Files。左で選んだ design.zig のソースが右に行番号付きで表示されている。">
</picture>

ソース版で `zig build files -- src` を実行します。**/design** と入力して絞り込み、**Tab** で本文に移ります。56 列では Tab で[一覧](docs/files-list.png)と[本文](docs/files-preview.png)を切り替えます。**Enter** で絶対パスを標準出力に返し、**Esc** で一つ前の状態に戻ります。

[Files](docs/FILES.ja.md) は左右のペインで[デザインシステム](docs/DESIGN.ja.md)を共有します。[明るい配色と広めの余白](docs/files-paper.png)に変えることも、部品を一つだけ調整したり[本文を自分で描画](examples/files_preview.zig)したりすることもできます。2 行目では [38 列の画面を固定](docs/layout-viewer.png)して、[見切れとコントラスト](docs/LAYOUT-INSPECTION.ja.md)を調べられます。**F12** で通常の操作に戻ります。Files は v2.0.0 公開後のソース版で試せます。

```sh
zig build files -- --theme paper \
  --density spacious src
zig build files -- --inspect-layout 38 14 \
  --filter target reports
```

## グラフからデータを選ぶ

<picture>
  <source media="(max-width: 700px)" srcset="docs/plot-narrow.png">
  <img src="docs/plot.png" alt="3 つの黒体放射スペクトル。5,772 K の曲線がピークを迎える 502 nm 付近に縦のカーソルがある。">
</picture>

`sh demo.sh plot` を実行し、**2** で [5,772 K のスペクトル](docs/PLOT.ja.md)を選びます。**← →** で 502 nm にあるピークを探してください。グラフはウィンドウに合わせて点を間引いて描画します。[文字セルでの表示](docs/plot-cells.png)でも、元の測定値はすべて残っています。

POSIX シェルのフォアグラウンドで、手元の CSV も試せます。次の例では 4 秒の値が空なので線が途切れます。グラフをドラッグして **Enter** を押すと、見出しと表示範囲の行が `cat` に届きます。1 点だけ欲しいときは **e** を押します。

```sh
printf '%s\n' seconds,ms 0,6 \
  1,9 4, 10,85 16,8 |
  sh demo.sh plot --tty - | cat
```

## 作例を試す

[スクリーンショットの一覧](docs/contact-sheet.png)も Tidal で作った[画像ビューア](docs/TILES.ja.md)です。裏で PNG を読み込み、選んだファイルのパスを返します。[画面を再現する](docs/TERMINAL-CAPTURES.md)

| コマンド | 試せる操作 |
| --- | --- |
| [`zig build preferences`](docs/PREFERENCES.ja.md) | 設定を編集し、確認後に JSON を返す。日本語は `-- --ja`。 |
| [`zig build easing`](docs/MOTION.ja.md) | ベジェ曲線の制御点をドラッグして CSS に書き出す。 |
| [`zig build palette`](docs/PALETTE.ja.md) | 256 色に減色した後のコントラストを調べる。 |
| [`zig build timings`](docs/TRACE.ja.md) | 遅いフレームを見つけ、前後の区間を選ぶ。 |
| [`zig build sheet`](docs/SHEET.ja.md) | 日照時間の表をキーボードで矩形選択する。 |
| [`zig build logs`](docs/LOGS.ja.md) | 複数のログからエラーを探し、仕切りを動かして前後を読む。 |
| [`zig build jobs`](docs/JOBS.md) | End で 10 万件の最後に移動する。行のラベルを作るのは表示範囲だけ。 |
| [`zig build demo`](docs/GRAPHICS.md#horizon) | 波を調べ、結び目を回し、Unicode 文字の中身を見る。 |

[Changes](docs/DIFF.ja.md) では差分の左右どちらかで行を選び、パスと行番号を返せます。2 件以上のコミットがある Git リポジトリで [Review](docs/GIT-REVIEW.md) を開くと、[直近の変更の分布図](docs/git-review-map.svg)からファイルを探せます。

```sh
zig build changes -- \
  --sample --split --pick
zig build review -- \
  --base HEAD~1 --map
```

Python の作例では[翻訳後のラベル幅をピクセル単位で確認](docs/LABELS.ja.md)できます。対話を必要としないパイプラインには、標準出力のデータを変えずに標準エラー出力へ進捗を表示する [Meter](docs/LIVE.ja.md) があります。

v2.0.0 の Linux x86-64 版 Jobs は約 207 KiB です。キャッシュを温めて 60 回起動したとき、擬似端末に最初の画面が届くまでの中央値は **2.06 ms** でした。[6 つのアプリの起動時間とメモリ使用量](docs/PERFORMANCE.md#起動時間とメモリ)

ブラウザーで試すには、HTML の生ファイルをダウンロードして手元で開きます。[Horizon](TidalDemo.html) · [部品ギャラリー](TidalKit.html) · [Studio](TidalStudio.html) · [セッション閲覧](TidalSession.html)

## 配布の前に

- [キーボードと配色](docs/ACCESSIBILITY.md)、[日本語入力](docs/IME.md)、[文字幅](docs/TEXT-WIDTH.md)、[狭い画面のレイアウト](docs/ARRANGE.ja.md)を確認する。
- [性能の測定結果](docs/PERFORMANCE.md)、[入力遅延](docs/TYPING.md)、[設計の考え方](docs/ECOSYSTEM.md)、[移行ガイド](docs/PORTING.md)を読む。
- [変更を提案する](CONTRIBUTING.ja.md)（[英語版](CONTRIBUTING.md)）前に `zig build test test-apps` を実行する。[AI 向けの実装ガイド](docs/AI.ja.md)・[スキル](skills/tidal-kit/SKILL.md)・[変更履歴](CHANGELOG.md)・[セキュリティ方針](SECURITY.md)

[MIT ライセンス](LICENSE) · [第三者の著作物](NOTICE)
