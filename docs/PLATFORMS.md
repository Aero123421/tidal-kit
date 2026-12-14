# ネイティブ端末と対応範囲

このページの対象は Zig の `ui.Terminal` と `ui.run` です。Node.js の `runApp` は Node.js 側で端末を管理します。C ABI の描画関数、Wasm、Python の描画ラッパーは端末設定を変更しません。

## 配布バイナリの実行時依存

2.0.0 のローカルビルドでは、4 対象で、各 24 アプリと 2 共有ライブラリのヘッダーを[検査](VALIDATION.md#runtime-dependencies)しました。

| 対象 | 直接参照する共有ライブラリ |
| --- | --- |
| Linux x64・arm64 | ELF インタープリターと `DT_NEEDED` の指定なし |
| macOS arm64 | `/usr/lib/libSystem.B.dylib`。最小対象は macOS 13 |
| Windows x64 | `KERNEL32.dll` と `ntdll.dll`。Editor は `ADVAPI32.dll` も参照 |

組み込むアプリの依存関係は別に確認してください。たとえば Python から使う場合は Python の実行環境が必要です。[Git レビュー](GIT-REVIEW.md) は外部コマンドの `git` を使います。

## 対応状況

以下は過去のリリースを含む実装・試験範囲です。2.0.0 の試験結果は [検証記録](VERIFICATION.md) を参照してください。

| 対象 | 実装 | 確認した範囲 |
| --- | --- | --- |
| Linux x86-64 | POSIX termios、poll、端末サイズ取得 | デモ起動、リサイズ、キー、マウス、色、貼り付けの中断、通常終了・シグナル受信・標準出力切断・画像出力停止時の入力設定の復帰を擬似端末で確認。Kitty はヘッドレスの実パーサーも使用 |
| Linux arm64 | POSIX termios、poll、端末サイズ取得 | [QEMU 上](ARM64.md) でコア、配布アプリの表示・集計、UTF-8 とパイプ選択、C 共有ライブラリと Go を確認。GitHub の arm64 ランナーでも配布 ZIP を検査 |
| macOS arm64 | POSIX、libc の ioctl | macOS 15 ランナーで配布 ZIP、擬似端末の入出力、C クライアントを確認。デスクトップ上の IME は未確認 |
| Windows x86-64 | Win32 コンソール入力と VT 出力 | [Wine](WINDOWS-QA.md) で出力と DLL を使う C クライアントを実行。専用コンソールで日本語と絵文字の入力、保存、画面バッファ、コードページの復元を検査。Windows Server 2025 ランナーで配布 ZIP と MSVC による C の静的リンクを確認 |

Zig 0.14.1 でライブラリをビルドします。直接組み込む場合、macOS では libc をリンクしてください。Linux と Windows でデモをビルドする際に libc は不要です。

```sh
zig build -Doptimize=ReleaseSafe
zig build -Dtarget=aarch64-linux-gnu -Doptimize=ReleaseSafe --prefix out/linux-arm64
zig build -Dtarget=aarch64-macos -Doptimize=ReleaseSafe --prefix out/macos
zig build -Dtarget=x86_64-windows -Doptimize=ReleaseSafe --prefix out/windows
```

Linux や macOS でのローカル起動は `./zig-out/bin/demo`、Windows PowerShell では `.\zig-out\bin\demo.exe` を使用します。クロスビルド先のファイルは対応する OS に移してから起動してください。

## 標準ループの設定

```zig
const hints = ui.app.Capabilities.detect();
try ui.run(allocator, &model, .{
    .terminal = .{ .mouse = true, .focus = true, .paste = true },
    .fps = if (hints.ssh) 12 else 30,
    .max_redraw_fps = if (hints.ssh) 15 else 0,
    .quit_on_ctrl_c = false,
});
```

上の例は Ctrl+C をアプリの `event` に渡します。独自の終了キーを用意して `.quit` を返してください。既定では Ctrl+C で終了します。

- `ui.app.Capabilities.detect()` は環境変数だけを調べ、端末への問い合わせは送りません。色、動きの抑制、SSH と多重化のヒントを返します。接続方式の判定には SSH_CONNECTION / SSH_TTY と TMUX / STY を使います。
- `.mode` を指定すると `.rgb`、`.indexed`、`.mono` のどれかを選べます。自動設定では空でない NO_COLOR を最優先します。次に COLORTERM が truecolor または 24bit、TERM が -direct で終わる、または WT_SESSION が空でない場合は RGB を選びます。続いて TERM=dumb はモノクロ、-256color は 256 色、それ以外は RGB とします。モノクロでもカーソル移動や属性変更には VT 機能を使います。
- TIDAL_REDUCED_MOTION または REDUCE_MOTION に 1、true、yes、on のいずれかを指定すると、自動アニメーションのための定期描画を止めます。サイズ変更や入力による再描画は続きます。`.reduced_motion` による明示設定が優先されます。描画中は `frame.reduced_motion` で分岐できます。`frame.seconds` はそのまま経過します。
- `.fps` の既定値は 0 です。この場合もサイズ変更を確認するため最大 200 ms ごとに起きます。フォーカスを報告する端末では、フォーカスを失うと定期描画を止め、復帰時に画面全体を再描画します。
- ボタンを押したままの移動は `.mouse.kind == .move` で受け取れます。座標は可視ウィンドウ左上基準の 0 始まりです。端末側の選択やホイールの設定、リモート接続が報告を妨げることがあります。

### 入力が続くときの描画

`.fps` はアニメーションの更新頻度です。`.max_redraw_fps` は入力による再描画も含めた上限です。どちらも設定可能な最大値は 240 です。文字表示の既定値はどちらも 0 で、入力時にすぐ描画します。イベントを処理するたびに大きな画像を送るときは、後者を指定して同じ描画間隔内の変更をまとめられます。最後の変更はアニメーション停止中でも次の描画時刻に反映されます。

独自のバックエンドは `nextFrameNs() u64` で直前の描画開始時点から次の描画までの推奨間隔を返せます。入力による再描画では推奨間隔のうち最大 100 ms を適用し、明示した `.max_redraw_fps` の上限も守ります。キーボード入力や終了操作の処理は次の描画時刻を待ちません。描画関数が戻るまではイベントを処理できません。端末への書き込み待ちにも同じ制約があり、後述の単独実行モードでは一部の終了操作を受け付けます。

UTF-8 の途切れた文字や Windows の UTF-16 サロゲートペアには `.terminal.unicode_ms`（既定 500 ms）の待ち時間を使います。単独の Escape の判定は `.terminal.escape_ms`（既定 35 ms）です。UTF-8 の途中で期限が切れた場合は不完全な文字を U+FFFD に置き換えます。ブラケット付き貼り付け区間の内容はバイト列で渡し、このタイムアウトを適用しません。

## POSIX で単独実行するアプリ

同梱の Zig デモとエディタは、次の設定で端末を開きます。ライブラリの既定値は `false` です。既存のアプリに組み込む場合は、ホスト側のシグナル処理と競合しないよう既定値を使ってください。Windows にはこの設定による変更はありません。

```zig
try ui.run(allocator, &model, .{
    .terminal = .{ .standalone = true, .mouse = true, .focus = true },
});
```

- 端末の使用中だけ SIGTERM、SIGHUP、SIGINT と SIGWINCH のハンドラを登録します。SIGWINCH は再描画を、残りは終了を要求し、通常のループで入出力の後始末を行って以前のハンドラに戻します。同時に有効にできるのは 1 件です。外部シグナルでの終了では、エディタは未保存の内容を自動保存しません。
- 標準ループは可能なら同じ端末を出力用に別途開き、ノンブロッキングで書き込みます。再度開けない場合は標準出力のファイル状態フラグを一時的に変更するため、同じファイル記述を共有する他のプロセスから同時に操作しないでください。独自ループは描画に `ui.terminal.frameWriter(&tty)` を使います。`tty.writer()` は従来の生の出力先です。
- Inspect、Studio、Hybrid、Stream、Changes、Coast はさらに `.terminal.quit_during_output = true` としています。書き込みが詰まったときも Q、q、Ctrl+C で終了できます。入力は順番に最大 128 イベントまで先読みし、貼り付け中の Q は通常のキーとして扱いません。書き込み待ちで先読み枠が埋まったときだけ、同じボタンと修飾キーで連続したマウス移動を最新の位置にまとめます。軌跡を描くなど全点が必要な場合は、このオプションを使わずに入力を処理してください。押下、解放、キー入力は別々に保持します。先読み枠が埋まった場合は出力の再開を待つか、外部から SIGTERM を送ります。Q や Ctrl+C を入力や保存確認に使うアプリでは、このオプションを無効のままにしてください。
- 終了時に画像の削除や画面モードの復帰を送信できない場合、書き込みの待ち時間を合計 80 ms に制限して入力設定を復元します。読み手が完全に停止した状態では、カーソルや代替画面など端末側の表示が戻らない場合があります。端末の切断、SIGKILL、パニックの後の復帰は保証できません。

`.controlling_tty = true` でフォアグラウンドの `/dev/tty` を開き、プロセスの標準入出力をパイプに残せます。`.inline_rows = 6` なら通常画面の 6 行以内に表示し、マウスを使いません。[パイプ用の例](TERMINAL.md) を参照してください。単体アプリは端末が短時間だけ縮んで元の大きさに戻った場合にも再描画します。[tmux の検証](TMUX.md) もあります。組み込み時にはホストがシグナルを管理します。周期的な確認だけでは、この短いリサイズを見落とすことがあります。

### 貼り付けの終了通知が届かないとき

単独実行モードでは入力が **500 ms 以上** 止まった後、Ctrl+C を単独で押すと、未完の貼り付けを中止します。デモは終了します。エディタは入力済みの編集内容を保持し、途中まで受け取った貼り付けを捨てます。終了通知が届くまで後続の入力を無視します。通知が届かないときは、転送が停止したことを確認し、もう一度 500 ms 以上待って Ctrl+C を単独で押してください。`Input resumed` が表示されたら編集を続けられます。

ホストがシグナルを管理する場合は、Zig の `.terminal.interrupt_paste = true`、C の `TIDAL_INTERRUPT_PASTE`、Node.js の `interruptPaste: true` で中止操作を有効にできます。Go の `RunCLI`、`PickCLI`、`PickManyCLI` と Python の `handle_signals="cli"` にもこの操作が含まれます。

Linux と macOS では読み取り 1 回分が Ctrl+C の 1 バイトだけの場合に判定します。転送の切れ目で同じ 1 バイトが届くと、本人の操作と区別できません。転送データを必ずそのまま受け取るには両方の設定を無効にします。Windows ではネイティブの Ctrl+C キー入力が必要です。無入力時間だけで通常キーに戻ることはありません。`ui.input.Parser` 単体は従来どおり貼り付けをバイト列として扱います。

独自のモデルで編集内容を保持するには `pub fn pasteRecovery(self: *Model, discarding: bool) void` を実装します。`true` で貼り付け用バッファを破棄し、`false` で再開を表示します。未実装の場合、標準ループは中止操作で終了します。`Terminal.next` を直接使う場合は `error.PasteInterrupted` と `error.PasteResumed` を処理してください。

## Windows コンソール

Windows Terminal など、VT 出力を有効にできるコンソールが必要です。既定では標準入出力の両方にコンソールハンドルを使います。パイプやファイルからデータを読み書きする場合、`.controlling_tty = true` を指定すると、接続済みのコンソールから専用の `CONIN$` と `CONOUT$` を開きます。画面の復元後に結果を標準出力へ書けば、リダイレクト先に描画用の制御文字が混じりません。[Windows のテスト方法](WINDOWS-QA.md) に確認手順があります。

Windows では全画面表示を使います。`inline_rows` に正の値を指定すると、初期化前に `UnsupportedTerminalOptions` を返します。コンソールがない場合は `NotATerminal`、VT 出力が使えない場合は `VirtualTerminalUnavailable` になります。バッチ処理では `Renderer.present` に出力先の writer を渡す方法もあります。

- 出力は UTF-8、入力は ReadConsoleInputW から取得する UTF-16 です。サロゲートペアを組み合わせ、方向キー、F1〜F12、主要な編集キー、修飾キーをイベントに変換します。
- マウスボタン、ドラッグ、縦横ホイール、フォーカスはホストからレコードを取得できた場合に処理します。ウィンドウサイズには画面バッファ全体ではなく可視範囲を使います。
- 有限時間の `Terminal.next` はサイズ変更の通知でも `null` を返します。続けて `size()` で可視範囲を読み直します。表示範囲の外でドラッグが終了した場合は、端のボタンを押さないように範囲外の座標でボタン解放を通知します。
- 貼り付けの開始・終了が通知された場合は、その区間の文字を UTF-8 の paste イベントとして渡します。ホストによっては貼り付けが通常のキー入力として届き、アプリ側では区別できません。貼り付けを無条件でコマンドとして実行しないでください。
- 実行中は Quick Edit を無効化し、出力コードページを UTF-8 にします。コードページはコンソール共有の設定です。同じコンソールから別プロセスが同時に入出力する構成を避けてください。

## 終了時の復帰と実機確認

`ui.run` は通常終了時に復帰結果をチェックします。手動で `Terminal.init` を使う場合は、初期化の直後に `defer tty.deinit();` を置き、終了時のエラーを扱うなら `try tty.restore();` を呼びます。POSIX では元の termios、Windows では入力・出力モード、出力コードページ、カーソル表示、文字属性の復元を試みます。VT で設定したモードは一般的なシェルの既定状態に戻します。強制終了、パニック、端末の切断後は復帰を保証できません。

`zig build apps -Doptimize=ReleaseSafe` の後、`python3 tests/platform_console.py --prefix zig-out`（Windows は `py -3`）で端末の復帰を検査できます。Windows は分離したコンソールへ入力レコードを送り、POSIX は独立した擬似端末で、出力の切断、貼り付けの中止と再開、外部シグナル、Kitty 転送中に読み取りを止めた場合の終了と入力設定の復帰を確認します。[xterm の表示試験](XTERM.md) と [Fcitx 5・Anthy の変換試験](IME.md) は個別に実行します。

各ホストを実機で検証する際は次の順番で確認します。

1. ウィンドウを縮小・拡大し、全体が描き直されることを確認します。
2. 文字入力欄で全角文字と絵文字を入力し、左右キーや削除を確認します。
3. マウス操作を有効にしてクリック、ドラッグ、ホイールの位置を確認します。
4. 通常終了と Ctrl+C 終了の両方で、カーソル、入力エコー、元の画面が復帰することを確認します。Windows では実行前後の `chcp` の結果も比較します。
5. NO_COLOR と TIDAL_REDUCED_MOTION を入れた場合の表示を確認します。
