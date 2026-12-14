# 標準エラーに進捗を出し、標準出力にはデータを流す

[English](LIVE.md) · [転送メーターの実装](../examples/meter.zig) · [対話型の入力](TERMINAL.md) · [パイプの検査](../tests/meter.py)

ファイルのコピー中は標準入力と標準出力を両方使います。進捗を標準エラーに描けば、シェルで転送速度を見ながらデータを次の処理へ渡せます。完了した作業はグラフの上に 1 行ずつ残せます。描画処理は端末を開かず、キーを読み取りません。カーソルの表示、マウス、行の入力方式、自動折り返しの設定も変更しません。

## パイプに挟んで試す

Zig 0.14.1 でリポジトリ直下から実行します。フル SDK ならビルドを省き、`zig-out/bin/meter` の代わりに `sh demo.sh meter` が使えます。2 つ目のパイプでは、グラフの更新がわかるよう数秒かけてデータを送ります。

```sh
zig build apps -Doptimize=ReleaseSafe
printf 'abc' | zig-out/bin/meter --label Index --total 3 | wc -c
python3 -c 'import sys,time
for i in range(80):
    sys.stdout.buffer.write(bytes(65536))
    sys.stdout.flush()
    time.sleep(0.04)' | zig-out/bin/meter --total 5242880 | wc -c
```

`wc` が受け取るのは 3 バイト、次は 5,242,880 バイトです。標準エラーをリダイレクトするか `--plain` を付けると、最後のコマンドの標準エラーには `Transfer  5242880 bytes` だけが残ります。`--label` で転送名を変えられます。標準入力と標準出力はどちらもファイルかパイプに接続します。どちらかが端末なら終了コードは 2 です。

総量が分かるときは、バーで転送済みの割合、小さなグラフで直近の転送速度を示します。長さが不明なときは `--total` を省きます。転送開始から 100 ms は途中経過を出しません。その後は書き込みの完了時に最大毎秒 10 回、動きを減らす設定では毎秒 1 回まで更新します。入力待ちの間にタイマー用のスレッドは動きません。コピーバッファは 64 KiB です。

`--total` は入力の末尾でサイズも検査します。値が違っても **すべて転送してから** 終了コード 1 を返します。入出力エラーも 1 です。Bash でパイプ途中の失敗を拾うときは `set -o pipefail` を有効にします。書き込み済みのデータは巻き戻せません。長さが変わらない内容の変更も検出できません。

## ログに残す内容を選ぶ

通常のセルにステータスを描きます。別のタスクのログも含め、同じ出力先への書き込みを 1 か所にまとめて順に送ります。バッファ付きの出力先では、待ちに入る前にフラッシュしてください。

| 操作 | VT 対応端末 | プレーンテキスト |
| --- | --- | --- |
| `update` | 初回は全体、以後は差分を描画。変更がなければ 0 バイト | 出力なし |
| `log` | 履歴に 1 行追加。表示中の進捗があれば、その下に描き直す | メッセージと LF |
| `finish` | 最新の画面を残して次の行へ移動。呼ぶたびに 1 画面分を確定 | 行末の空白を除去し、各行に LF を追加 |
| `clear` | 表示中の進捗を消去。続けて呼んでも出力は増えない | 出力なし |

ログの 1 件には[セルと同じ文字の規則](TEXT-WIDTH.md)を適用します。長い行は端末の右端で自然に折り返します。CR、LF、エスケープ文字は代替文字になります。複数行は先に分割してください。ファイル用の出力を作っても次の端末描画の差分は消費しません。モノクロ表示でもカーソルの制御は使います。パイプ、ログリーダー、VT 非対応の端末にはプレーンテキストを選びます。

端末によっては合成絵文字を複数の全角文字として描きます。進捗表示の右端で折り返し用の列に届くおそれがあるときは、その文字の枠に `?` を表示します。これで次の行や消去位置のずれを防ぎます。プレーンテキスト、ログ、[スナップショット](SNAPSHOTS.ja.md)には元の文字が残ります。絵文字をラベルに使う場合は、できれば後ろに少し余白を取ってください。

Windows でバイナリデータを渡す場合は、`cmd.exe` で `meter.exe` を直接起動し、ファイルをリダイレクトしてください。古い PowerShell やスクリプトを経由すると、次の処理に渡す前に出力がテキストに変換されることがあります。

## Zig で進捗を表示する

リポジトリ直下に `live.zig` として保存します。テストでは CI のログに残る文字を照合します。実際のアプリでは 2 回の描画を作業の進捗に合わせて呼びます。

```zig
const std = @import("std");
const ui = @import("tidal");

fn build(r: *ui.Renderer, out: anytype, mode: ui.LiveOutput) !void {
    const c = r.canvas();
    _ = c.text(0, 0, "Build 1/2", .{});
    try r.presentLive(out, .update, mode);
    try r.presentLive(out, .{ .log = "Linked API" }, mode);
    _ = c.text(0, 0, "Build 2/2", .{});
    try r.presentLive(out, .finish, mode);
}

test "a redirected build keeps the log and final result" {
    var r = try ui.Renderer.init(std.testing.allocator, 12, 1);
    defer r.deinit();
    var buf: [128]u8 = undefined;
    var stream = std.io.fixedBufferStream(&buf);
    try build(&r, stream.writer(), .plain);
    try std.testing.expectEqualStrings("Linked API\nBuild 2/2\n", stream.getWritten());
}

pub fn main() !void {
    var r = try ui.Renderer.init(std.heap.page_allocator, 12, 1);
    defer r.deinit();
    r.setMode(ui.app.Capabilities.detect().mode);
    const err = std.io.getStdErr();
    const size = ui.terminal.liveSize(err);
    const mode: ui.LiveOutput = if (size != null and size.?.w >= 12) .tty else .plain;
    try build(&r, err.writer(), mode);
}
```

```sh
zig test -j1 --dep tidal -Mroot=live.zig -Mtidal=src/root.zig
zig run --dep tidal -Mroot=live.zig -Mtidal=src/root.zig
```

macOS ではシステムライブラリのリンクに `-lc` を追加します。この例で出力する文字は ASCII です。Windows のコンソールに日本語などを出力するときは、[メーター](../examples/meter.zig)と同様に 1 回分をまとめて `ui.terminal.writeUtf8` で書きます。

## ホスト言語から同じ処理を使う

| ホスト | 利用できる大きさの取得 | 途中経過の描画 |
| --- | --- | --- |
| [Zig 0.14.1](../src/terminal.zig) | `ui.terminal.liveSize(file)` | `r.presentLive(out, .update, .tty)` |
| [Zig 0.17.1](../bindings/zig17/README.md#write-progress-to-stderr) | `t.liveSize(.stderr)` | `canvas.renderLive(.update, .tty)` |
| [C11](../include/tidal.h) | `tidal_live_size(TIDAL_LIVE_STDERR, wh)` | `tidal_render_live(ctx, TIDAL_LIVE_UPDATE, 0, NULL, 0)` |
| [Rust](../bindings/rust/README.md#show-progress-without-reading-input) | `LiveStream::Stderr.size()` | `ui.render_live(Live::Update, LiveMode::Tty)` |
| [Go](../bindings/go/README.md#show-progress-without-reading-input) | `ui.LiveSize(ui.LiveStderr)` | `s.RenderLive(ui.LiveFrame{})` |
| [Python](../bindings/python/README.md#show-progress-on-stderr) | `live_size("stderr")` | `ui.render_live()` |
| [JS / TS](../bindings/js/README.md#show-progress-without-reading-stdin) | `process.stderr.columns`, `.rows` | `ui.renderLive()` |

ネイティブの寸法取得関数は右端に 1 列の余裕を確保した幅を返します。取得できなければプレーンテキストを選びます。Node では `isTTY`、`TERM`、実際の行数と列数を確認し、幅から 1 列引きます。リサイズ時には再取得します。プロンプトで編集も行う場合は[インラインの対話セッション](TERMINAL.md#inline-drawing)が使えます。

- 空行の先頭から始め、その行から画面下端までは表示専用に空けます。初回描画、ログの挿入、消去ではこの範囲を消すことがあります。表示行数は端末に収めます。端末によってはリサイズで以前の出力も折り返し直します。
- C は長さを返します。`tidal_output` を読む前に `TIDAL_RENDER_ERROR` を確認します。C、Zig アダプター、Rust の借用バイト列を残すときは、次の描画、リサイズ、破棄の前にコピーします。Go、Python、JS は独立したバイト列を返します。C インターフェースを経由するネイティブ版と Wasm 版では、`log` 1 件の上限は 1 MiB です。
- 他の描画処理に渡す前に進捗を確定または消去します。一部だけ書けた場合は、新しい描画開始行を用意してレンダラーの差分を無効にしてから再試行します。届いた可能性があるログをもう一度出すかは呼び出し側で決めます。

[8 種類のクライアント](../tests/live_parity.py)で全出力のバイト列を照合します。[端末の試験](VTERM.md)ではスクロールやリサイズ、シェルに戻った後のカーソル位置と表示行も確認します。
