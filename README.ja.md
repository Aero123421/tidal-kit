# Tidal Kit

**Zig製のターミナルUI（TUI）フレームワーク。** Zig・Rust・Goで、コマンドの途中に表示する選択画面から全画面アプリまで作れます。キー入力、クリック、リサイズは端末を開かずにテストで再現できます。JavaScriptからは同じ描画エンジンをWebAssemblyで使えます。

[English](README.md) · [ドキュメント一覧](docs/README.md) · [Zig](docs/ZIG.md) · [Rust](docs/RUST.md) · [Go](docs/GO.md) · [TypeScript](bindings/js/README.ja.md) · [AI向け実装ガイド](docs/AI.md) · [MIT](LICENSE)

![プロジェクト一覧をinvoiceで絞り込み、確認画面でInvoice exportを完了にする操作](docs/tour.svg)

[Projects](examples/projects.zig)を84列×20行で操作し、実際の描画結果4枚を[再生用のSVGに変換](examples/tour.zig)しました。[静止画を見る](docs/projects.svg)

## まず動かす

リポジトリのルートで **[Zig 0.14.1](https://ziglang.org/download/)** を使って実行します。Zigのコアに外部パッケージは不要です。[RustとGoの導入手順](#rustとgoで使う)もあります。

```sh
zig build projects
```

`invoice` と入力して **Enter** で確認画面を開き、もう一度 **Enter** を押すと完了です。画面の幅を狭めると、詳細が一覧の下に移ります。**Esc** で絞り込みを解除し、大文字の **Q** で終了します。変更はアプリを閉じると消えます。

ビルド済みのSDKをLinux・macOSで使う場合は、実行権限を保つために `unzip` で展開します。展開先の `tidal-kit` に移動して `sh demo.sh projects` を実行します。WindowsのPowerShellでは `.\demo.ps1 projects` で起動できます。

ブラウザで試すなら、手元に保存した [TidalKit.html](TidalKit.html) をブラウザで開いてください。[作業履歴と画像の比較](TidalSession.html)や[アニメーション制作](TidalStudio.html)もオフラインで試せます。いずれも日本語と英語を切り替えられます。

## 自分のアプリを作る

ビルド設定、テスト、SDKのソースが入ったディレクトリを生成します。上のアプリは `projects`、最小構成は `counter`、複数行の入力画面は `compose`、大量の行を扱う一覧は `jobs` です。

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

## いつもの作業に組み込む

LinuxまたはmacOSのフォアグラウンド端末で、リポジトリのルートから実行します。都市を選んだあと、作業中のGit差分を表示します。

```sh
zig build apps
printf '%s\n' London 東京 Lima | zig-out/bin/choose
git diff --no-color | zig-out/bin/changes --split
```

選択画面は標準入力から候補を読み、制御端末にUIを表示し、選んだ1行だけを標準出力に返します。差分画面は **s** で表示形式を切り替えても選択中の行を保ちます。手元に差分がないときは `zig build changes -- --sample --split` を試してください。

![2ファイルの変更前と変更後を、元の行番号を付けて左右に並べた差分画面](docs/changes.svg)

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
