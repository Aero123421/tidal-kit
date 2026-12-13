# Tidal Kit

Zig製のターミナルUI（TUI）フレームワークです。**Zig・Rust・Go** で対話型のツールを作り、キー入力やリサイズ、そのときの画面までテストで再現できます。

[English](README.md) · [ドキュメント一覧](docs/README.md) · [Zig](docs/ZIG.md) · [Rust](docs/RUST.md) · [Go](docs/GO.md) · [TypeScript](bindings/js/README.ja.md) · [AI向け実装ガイド](docs/AI.md) · [MIT](LICENSE)

<picture>
  <source media="(max-width: 700px)" srcset="docs/horizon-narrow.svg">
  <img src="docs/horizon.svg" alt="開始から2秒のHorizon。白いひし形が波の上の1点を示し、下のグラフにはその点の高さの変化が映る。">
</picture>

**デモを起動したら、水面をクリックしてみてください。** 白いひし形がその列の波の高さを示し、下のグラフで前後12秒の変化を追えます。[Horizon](examples/demo.zig) の水面は点字、夕日はブロック文字で描いています。

**Zig を入れずに試す**　GitHub の [TidalDemo.html](TidalDemo.html) で **Download raw file** を選び、保存したファイルをブラウザで開いてください。端末版と[同じ Zig コード](examples/demo_web.zig)がオフラインで動きます。画面サイズを変えたり、好きな瞬間を SVG で保存したりできます。

[Zig 0.14.1](https://ziglang.org/download/) と36列×12行以上のフルカラー対応端末を用意し、クローンしたリポジトリで実行します。Zigのコアに外部ライブラリは不要です。

```sh
zig build demo
```

ドラッグか **A** と **D** で測る位置を変え、**[** と **]** で0.25秒ずつ時間を進めたり戻したりできます。**Space** で一時停止・再開、**T** で配色を変更。**Tab** を押すと、[結び目](docs/GRAPHICS.md#orbit)をドラッグや **WASD** で回せます。もう一度押すと[文字の幅とバイト列を調べる画面](docs/GRAPHICS.md#type)に移ります。**Ctrl+C** で終了します。[波の描き方](examples/ocean.zig) · [この画面を出力する](docs/GRAPHICS.md#horizon)

## どの変更から読むか、地図で決める

[Tidal自身の変更履歴を開いた画面](docs/GIT-REVIEW.md)です。横に並んだ棒はそれぞれ1ファイル。追加した行は上に、削除した行は下に伸びます。狭い画面では隣り合うファイルが1本の棒にまとまります。気になるグループを選び、**Enter** で拡大できます。

<picture>
  <source media="(max-width: 700px)" srcset="docs/git-review-map-narrow.svg">
  <img src="docs/git-review-map.svg" alt="Tidal Kitの変更57ファイルを一覧表示。オレンジ色の印はsrc/diff.zigの位置を示し、狭い画面ではそのファイルを含むグループを示す。">
</picture>

Gitを用意し、コミットが2件以上あるクローンで直近の変更を開きます。

```sh
zig build review -- --base HEAD~1 --map
```

**Enter** でファイルを開き、コードの上にある棒をクリックすると、該当箇所に移動します。**/** で検索、**m** で地図に戻ります。**Space** で確認済みにすると、次の未確認ファイルが開きます。100列×20行以上のカラー端末では、サイドバーに浮かぶ船が進み具合を示します。**v** で絵を隠し、**q** で終了します。[レビューアー](examples/review.zig)はファイルの編集やステージ操作を行いません。

<picture>
  <source media="(max-width: 700px)" srcset="docs/git-review-narrow.svg">
  <img src="docs/git-review.svg" alt="同じファイルを開いた画面。上部に変更の分布、下に構文の色分けと行内の変更部分を強調したZigコード。">
</picture>

[グラフ](docs/CHARTS.md)と[差分ビュー](docs/DIFF.md)はZig・Rust・Goで使えます。[共通テスト](tests/review_parity.py)では、同じ操作の後に表示される文字と、RGBの色情報を含む端末出力を照合します。

<details>
<summary>端末を狭めても、同じ変更を読み続ける</summary>

<picture>
  <source media="(max-width: 700px)" srcset="docs/changes-narrow.svg">
  <img src="docs/changes.svg" alt="2ファイルの差分を表示するChanges。画面の幅に合わせて変更前後を左右または上下に表示。">
</picture>

`zig build changes -- --sample --split` を実行し、**n** で次の変更箇所に移動してから、幅を72列未満に縮めてみてください。[差分ビュー](examples/changes.zig)が選択中の行を保ったまま1列に切り替わります。幅を広げると左右の比較に戻ります。[48列](docs/changes-narrow.svg)と[96列](docs/changes.svg)の表示を比較できます。

</details>

### パイプで使う

LinuxかmacOSのフォアグラウンド端末では、パイプで差分を `changes` に渡したり、途中に選択画面を挟んだりできます。選択画面は制御端末に描かれ、選んだ1行だけが標準出力に返ります。

```sh
zig build apps
git diff --no-color | zig-out/bin/changes --split
printf '%s\n' London 東京 Lima | zig-out/bin/choose
```

## 1種類の文字で海辺を描く

<picture>
  <source media="(prefers-reduced-motion: reduce)" srcset="docs/coast-still.svg">
  <img src="docs/coast.svg" alt="夕暮れの海に浮かぶヨットと灯台。Tidal Kitの文字の下をカモメが飛び、水面で夕日が揺れる。">
</picture>

**この絵に使った文字は `▀` の1種類です。** 文字色でセルの上半分、背景色で下半分を塗ると、160列×36行の端末に160×72個の色を置けます。[タイトルの文字も、カモメも、波に映る夕日も](examples/coast_art.zig)同じ仕組みで描いています。

```sh
zig build coast
```

波をクリックするか **I** を押すと、時間が止まり、選んだセルの上下のRGB値が見えます。矢印キーで移動、**Space** でコマ送り、もう一度 **I** で再生に戻ります。**T** でタイトルを消し、**Q** で終了します。

上の[アニメーション](examples/coast_svg.zig)は、[実際のアプリ](examples/coast.zig)から48フレームを記録したものです。変化のないセルは飛ばすので、端末に書き出す文字数は初回が **5,760文字**、続く47フレームは中央値で **294文字**。`zig build coast -- --stats` で同じ条件の測定を再現できます。

<details>
<summary>波の反射を1セルだけZigで描く</summary>

160列×36行で `TIDAL_REDUCED_MOTION=1` を設定して起動し、**I** を押した画面です。十字の位置は左上を原点として `(80, 28)`。上半分は夕日の金色で、下半分は海の青です。

![kittyで起動したCoast。選択した1セルは上が #ffce6d、下が #416a92。](docs/coast-inspect.png)

`draw` に渡される `ui.Canvas` を `c` とすると、セルの上端は `2 × 28`、下端はその次の行です。

```zig
const pixels = ui.graphics.Pixels.half(c);
pixels.plot(80, 56, 0xffce6d);
pixels.plot(80, 57, 0x416a92);
```

</details>

## 文字セルとピクセルで描き比べる

<table>
  <tr><th width="50%">120列×36行</th><th width="50%">960×576ピクセル</th></tr>
  <tr>
    <td><img src="docs/cells.jpg" width="100%" alt="文字セルで描いたAlpine。階段状の山の稜線と操作パネル。"></td>
    <td><img src="docs/alpine.jpg" width="100%" alt="RGB画像で描いたAlpine。細かな稜線と光の反射。"></td>
  </tr>
</table>

`zig build studio -- --auto --scene 3` で[Studio](examples/studio.zig)を起動します。対応するローカル端末ではKitty画像プロトコルを使います。**Space** で一時停止して **M** を押すと、同じ瞬間を文字セルで見られます。初めから文字セルで描くには `zig build studio -- --cells --scene 3` を使います。[描画の仕組み](docs/GRAPHICS.md)

[Studio](TidalStudio.html)、[部品ギャラリー](TidalKit.html)、[作業履歴と画像の比較](TidalSession.html)は、手元に保存したHTMLファイルをブラウザで開いても試せます。いずれもオフラインで動き、日本語と英語を切り替えられます。

## いつもの作業に組み込む

| 用途 | ルートから実行するコマンド | 試せること |
| --- | --- | --- |
| [コマンド検索](docs/COMMANDS.md) | `zig build commands` | Ctrl+Pで開き、`show log` で名前と別名を組み合わせて検索 |
| [10万件のジョブから選択](docs/JOBS.md) | `zig build jobs` | Endで末尾に移動し、表示に必要な行だけラベルを生成 |
| [複数行の文章を編集](docs/TEXTAREA.md) | `zig build compose` | Enterで改行し、Ctrl+Sで呼び出し元に本文を返す |
| [ビルドログを追跡](docs/STREAMING.md) | `zig build stream -- --sample` | 保存行数を制限し、受信中でも過去のログを読む |
| [バックグラウンド処理](docs/WORKERS.md) | `zig build worker -- --sample` | Enterでハッシュ計算を開始し、ワーカーから画面を更新 |
| [アニメーションを操作](docs/HYBRID.md) | `zig build hybrid` | 文字セルとKittyの画像表示で風の調節や一時停止を試す |
| [AIの作業をレビュー](docs/SESSION.md) | `node examples/session.mjs` | 作業履歴をたどり、関連する画像をローカルで比較 |

実運用では[キーボード操作と配色](docs/ACCESSIBILITY.md)、[日本語入力](docs/IME.md)、[文字幅の制約](docs/TEXT-WIDTH.md)、[端末と標準入出力の分離](docs/TERMINAL.md)もご確認ください。

## 自分のアプリを作る

![Projectsの一覧と、選択中のプロジェクトの進捗、直近7日間の作業量。](docs/projects.svg)

[Projectsのテンプレート](docs/STARTERS.md)には検索できる一覧、詳細ペイン、確認ダイアログがあります。ビルド設定、SDKのソース、テストを含むディレクトリを生成します。ほかに `counter`、`compose`、`jobs` を選べます。

```sh
zig build new -- review --template projects
cd review
zig build test
zig build run -- --snapshot 60 17
```

実際に操作するときは `zig build run` を実行します。データや部品、配置は `main.zig` で変更できます。既存のプロジェクトには[Zigモジュール](docs/EMBED.md)を追加できます。[Zig 0.17.1用のアダプター](bindings/zig17/README.md)もあります。

<details>
<summary>チェックボックスとボタンを使ったZigアプリの全コードを見る</summary>

リポジトリのルートで `zig build new -- build-view` を実行し、`build-view/main.zig` を次のコードに置き換えます。`build-view` で `zig build run` を実行してください。Enterでチェックを切り替え、TabでCloseに移動し、Escで終了します。`.details` の指定でモデルの同名フィールドとチェックボックスが連動します。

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

### 操作と表示をテストする

画面の状態はアプリが持ちます。`event` で入力を処理し、必要なときに再描画を要求します。`draw` では[型付きのUI部品](docs/COMPONENTS.md)を組み合わせたり、`Canvas` に直接描いたりできます。テストでは入力するバイト列と時刻を指定して、同じ処理を実行できます。

次のテストを `review/main.zig` の末尾に追加し、`review` で `zig build test` を実行します。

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

[画面テスト](docs/TEST-SCREEN.md)では、リサイズ、途中で分割されたキー入力、クリック、文字入力位置の確認、ANSI出力やSVGの保存もできます。実際の端末を開いたり、時間の経過を待ったりする必要はありません。

## RustとGoで使う

候補の絞り込み、複数行編集、仮想リスト、コマンド検索、差分表示、ワーカー通知、画面テストを利用できます。既存のCLIには[Rust・Go用の単体パッケージ](docs/INSTALL-NATIVE.md#add-tidal-to-an-existing-cli)を展開し、依存先として指定できます。ZigやPythonがない環境でもオフラインでビルドできます。

新規作成にはPython 3.9以上と静的リンク対応の環境が必要です。ソースから始める場合は `zig build native-static -Doptimize=ReleaseSafe` を一度実行します。フルSDKには静的ライブラリが含まれています。[開発環境の確認](docs/DOCTOR.md)には `python3 tools/doctor.py rust --template jobs` または `python3 tools/doctor.py go --template jobs` を使います。

**Rust 1.74以上** とCargo、ネイティブリンカー

```sh
python3 tools/new.py rust rust-jobs --template jobs
(cd rust-jobs && cargo test --offline && cargo run --offline -- --snapshot)
```

**Go 1.20以上** とcgo、Cコンパイラ

```sh
python3 tools/new.py go go-jobs --template jobs
(cd go-jobs && go test ./... && go run . --snapshot)
```

どちらも同じ80列×12行の画面を出力します。実際に操作するときはCargoの `-- --snapshot` またはGoの `--snapshot` を外します。生成された `sdk/` はソースと一緒に保管してください。

[C](include/tidal.h)、[Node.js 20以上](bindings/js/README.ja.md)、[React](bindings/react/README.ja.md)、[Solid](bindings/solid/README.ja.md)、[Python](docs/PYTHON.md)にも対応しています。言語別の機能は[ドキュメント一覧](docs/README.md)にまとめています。

## リリース状況と開発への参加

**2.0.0は公開前のリリース候補です。** 主な検証対象はLinux x86-64です。Linux arm64、macOS arm64、Windows x64はプレビューで、[検証できた範囲](docs/VALIDATION.md)がそれぞれ異なります。手元のバイナリは未署名です。

1.xからの更新は[移行ガイド](docs/MIGRATION.md)と[変更履歴](CHANGELOG.md)をご覧ください。採用を検討する際は[設計上の選択](docs/ECOSYSTEM.md)、[端末入力の応答時間](docs/TYPING.md)、[JavaScript描画の計測条件](docs/COMPARISON.md)も参考になります。

変更の提出前に `zig build test test-apps` を実行してください。[開発への参加](CONTRIBUTING.ja.md)や端末ごとの再現報告を歓迎します。非公開の報告には[セキュリティポリシー](SECURITY.md)をご利用ください。

[MITライセンス](LICENSE) · [利用素材・ライセンスの表示](NOTICE)
