# 自分のアプリに組み込む

新規の Zig アプリは `zig build new -- my-app` から始められます。[Zig の導入とテスト](ZIG.md) を参照してください。テンプレートは最小構成の `counter`、絞り込みと確認画面の `projects`、複数行入力の `compose`、10 万件の一覧の `jobs` の 4 種です。例えば `zig build new -- queue --template jobs` で一覧を生成します。Rust / Go は [静的リンクでの導入](INSTALL-NATIVE.md) と [手動時計を使ったテスト](TEST-SCREEN.md) から始められます。

既存の Rust・Go アプリには[言語と対象環境を選んで展開できるパッケージ](INSTALL-NATIVE.md#choose-a-package)もあります。展開先を `Cargo.toml` の `path`、または `go.mod` の `replace` で指定します。Zig と Python は不要です。

フル SDK での[環境確認](DOCTOR.md)には、使う言語に合わせて `python3 tools/doctor.py rust --template jobs` または `python3 tools/doctor.py go --template jobs` を実行します。既存の Rust・Go アプリに必要なファイルだけを置くには [`--library`](INSTALL-NATIVE.md#add-tidal-to-an-existing-cli) を使います。既存の Zig プロジェクトには[ソースの組み込み](EMBED.md)または [Zig 0.17.1 用アダプター](../bindings/zig17/README.md)があります。

対象 OS と実測範囲は [検証記録](VERIFICATION.md)、既存コードの変更点は [移行ガイド](MIGRATION.md) を参照してください。

| 入口 | ライブラリが受け持つこと | 利用側が受け持つこと |
| --- | --- | --- |
| Zig 0.14.1 の `ui.run` | 入力、再描画、端末の開始と終了 | モデル、イベント処理、描画、永続化 |
| Node 20 以降の `runApp` | TTY、入力、時刻、出力順、再描画の集約 | 状態、タスクの寿命、結果の受け渡し |
| JS、React、Solid の [view / View](TREE.md) | 配置、フォーカス、イベント配送 | 独自の描画と操作、割り当て範囲の順守 |
| [SessionView](SESSION.md) | 差分・履歴の表示、選択、検索、入力欄 | 情報源、画像原本、申請・実行の可否、保管 |
| [Rust](RUST.md) の `run`、[Go](GO.md) の `Run` | 入力、端末復帰、リサイズ、差分描画、定期更新 | `App` のイベント処理と描画。候補選択だけなら `pick` / `Pick` に文字列の一覧を渡す |
| [C](../include/tidal.h)、[Python](PYTHON.md)、Rust、Go、Wasm の描画 API | 描画面、文字幅、差分バイト列、プレーンテキスト | 端末モード、I/O、スケジューリング、リソースの破棄 |

## 最初の製品機能をひとつだけ移す

既存 CLI の「画像を確認してコメントを返す」画面を例にします。フル ZIP の `tidal-kit` 直下で次を実行します。Node.js 20 以降と npm が必要です。

```sh
node bindings/js/cli.js init notebook --embed
cd notebook
npm install --offline --ignore-scripts --no-audit --no-fund
npm test
npm start -- ../examples/review/desktop.png ../examples/review/mobile.png
```

矢印で対象を選び、Z で画像を拡大、`:` でメモを入力し、Enter で確定します。Q で終了すると、直近 512 件までのメモを JSON Lines として端末に出力します。メモを表示したくない場合は `main.js` の終了時の出力を削除してください。自動保存、外部送信、コマンド実行はありません。

- [main.js の元ファイル](../bindings/js/embed-main.js) が最大 8 枚の PNG とキャッシュの寿命を管理します。`onNote` に、利用側の保存処理を接続できます。同期コールバックで処理を予約し、失敗時の扱いはホストで決めます。
- [review.js の元ファイル](../bindings/js/embed-app.js) がアプリ固有のヘッダーと SessionView を合成します。選択中の撮影をメモに引き継ぎ、画像の原本に対する SHA-256 を渡します。識別情報を含むログや画像の保存先はホスト側で決めます。
- [review.test.js の元ファイル](../bindings/js/embed-check.js) は同じ `app` をテスト用の画面に渡します。生成後は親のソースツリーやネットワークに依存しません。全パッケージの導入試験は [packages.sh](../tests/packages.sh) にあります。

既存の npm プロジェクトには `npm install --ignore-scripts /path/to/tidal-kit-2.0.0.tgz` で追加します。React と Solid はそれぞれ [React 版](../bindings/react/README.md)、[Solid 版](../bindings/solid/README.md) を参照してください。`node_modules` の内部を直接参照する必要はありません。

## Zig のみで導入する

配布 ZIP の `dist/zig/tidal-2.0.0.tar.gz`（ソースツリーでは `python3 tools/zig_package.py` で作成） には Zig のビルド定義、ソース、ヘッダー、サンプル、フォントとライセンスを収録しています。配布物を既存プロジェクトの下に展開します。

```sh
mkdir -p vendor/tidal
tar -xzf /path/to/tidal-2.0.0.tar.gz -C vendor/tidal --strip-components=1
```

`build.zig.zon` の `.dependencies` に `.tidal = .{ .path = "vendor/tidal" }` を追加し、[build.zig](../starter/build.zig) と同様にモジュールを渡します。`vendor/tidal/build.zig` が存在することを確認してください。フル ZIP を使う場合は `starter` 内で `zig build run -Doptimize=ReleaseSafe` を直接実行できます。

```zig
const dep = b.dependency("tidal", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("tidal", dep.module("tidal"));
```

アプリでは `const ui = @import("tidal");` として利用できます。対話のない処理には `ui.Renderer` と `ui.snapshot` を使えます。`.standalone = true` はプロセスのシグナルを自分で管理できる単体 CLI 向けです。[端末設定](PLATFORMS.md) を確認してください。

## 端末を開かずに自動テストを書く

次は ESM の一例です。時刻は `render` に渡した秒数だけ進みます。実際の Wasm で描画します。

```js
import assert from "node:assert/strict";
import { TestScreen } from "tidal-kit/testing";

let rows = 0;
const app = {
  onEvent(e) { if (e.type === "key" && e.code === "enter") rows++; },
  draw(ui) { ui.clear(); ui.text(0, 0, "実行 " + rows); },
};
const screen = await TestScreen.create({ ...app, width: 32, height: 6 });
try {
  await screen.render();
  screen.press("enter");
  const frame = await screen.render(1 / 60);
  assert.equal(frame.rows[0].trimEnd(), "実行 1");
  assert.equal((await screen.render()).ansi.length, 0);
} finally {
  await screen.close();
}
```

`dispatch`、`press`、`paste` は解釈済みイベントを同期的に渡し、`pending` で再描画要求を確認できます。`resize` は次の全描画を要求します。各 `render` の完了を待ってから次の操作を行います。`ansi` は文字差分、`imageBytes` は画像プロトコルで送ったバイト数です。`text` は行末空白を含み、行区切りが LF、末尾改行なしです。全角文字を含む行の JS の長さはセル数と異なります。`close` の後で、ホストが作ったデッキを `destroy` してください。

テスト画面には実端末のフォント、入力バイト列の分割、信号、出力待ち、実際の画像ピクセル、IME は含まれません。[擬似端末テスト](../tests/notebook.py) と [実機確認手順](HOST-CHECK.md) を併用します。

## 本番で決めておくこと

1. `draw` と `onEvent` は同期処理です。ファイルやモデルの応答は外で待ち、結果をモデルに反映して `redraw()` を呼びます。同じ端末に複数の書き手を置かず、ログは別の出力先に渡します。途中終了には `AbortSignal` を渡せます。
2. 履歴は表示用の有限キャッシュです。永続ログと元画像をホストが保管し、再読込が必要な場合は [CaptureStore](CAPTURES.md) で識別します。トークンの途中経過や中間フレームがすべて端末に出る保証はありません。
3. 合意や処理の確定は表示済みの操作対象と版をホストで確認します。`draw` の完了から出力完了までの間に、利用者が見た内容を推定できない場合は確定操作を保留します。描画イベントの配送と永続処理の実行を分離します。
4. 操作が重要な情報にはテキスト表現も付けます。画像非対応端末ではセル表示になります。大きい画像、狭い端末、画像が失効した履歴を実データで確認してください。
