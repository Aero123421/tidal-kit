# Suspending a terminal app on Linux and macOS

Start an interactive app in the foreground. A background job that tries to open the shell's terminal fails with `NotForeground` before switching modes, even if it ignores `SIGTTOU`. A test harness can still attach standard input and output to a PTY without a controlling session.

For a Zig app that owns its process signals, use `.terminal = .{ .standalone = true }` with [`ui.run`](TERMINAL.md). The normal input loop handles suspension and continuation.

1. On `SIGTSTP`, the loop restores terminal settings and returns the screen to the shell before stopping. The handler only records a request. A long callback or blocked frame can delay the stop.
2. Run `fg` in the shell to continue. The app re-enters raw mode, re-enables its terminal features and requests a full repaint. Application state survives. On `bg`, it stops again while the shell owns the terminal.
3. Raw **Ctrl+Z** still reaches the application as a key. In Compose it undoes an edit. To bind that key to suspension instead, a standalone Zig app can call `std.posix.raise(std.posix.SIG.TSTP)` and handle the returned error in its key handler.

The loop respects existing handlers and ignored dispositions for the two job-control signals. Embedded hosts retain their own signal policy. A forced `SIGSTOP` gives the app no chance to clean up beforehand. On `SIGCONT` the standalone loop can restore input and repaint, but the shell may show leftover screen or mouse modes in the meantime. Windows and Wasm use different host mechanisms.

## Linux と macOS で端末アプリを一時停止する

対話型アプリはフォアグラウンドで起動してください。バックグラウンドのジョブがシェルの端末を開こうとすると、`SIGTTOU` を無視していても、端末設定を変更する前に `NotForeground` で失敗します。テストでは引き続き、制御端末を持たないプロセスの標準入出力に擬似端末を接続できます。

プロセスのシグナルを管理する Zig アプリでは、[`ui.run`](TERMINAL.md) に `.terminal = .{ .standalone = true }` を指定します。

1. `SIGTSTP` を受信すると、ループは端末設定を復元し、画面をシェルに返してから停止します。ハンドラーは要求を記録するだけです。コールバックや画面出力に時間がかかると、停止も遅れます。
2. シェルで `fg` を実行すると、アプリは状態を保持したまま raw モードと端末機能を再設定し、画面全体を再描画します。`bg` で再開しても、シェルが端末を使用中なら再び停止します。
3. raw モードの **Ctrl+Z** はキー入力としてアプリに届きます。Compose では直前の編集を取り消します。キーに一時停止を割り当てたい場合は、この設定の Zig アプリのキー処理で `std.posix.raise(std.posix.SIG.TSTP)` を呼び出し、エラーを処理します。

ジョブ制御用のシグナルに既存のハンドラーや無視の設定があれば、それを優先します。組み込み先のシグナル管理は変更しません。`SIGSTOP` による強制停止の前には端末を復元できません。`SIGCONT` で復帰するまで、画面やマウスの設定がシェルに残る場合があります。Windows と Wasm は対象外です。

## Private PTY regression test / 擬似端末での回帰テスト

```sh
zig build apps -Doptimize=ReleaseSafe
python3 tests/job_control.py --prefix zig-out
```
