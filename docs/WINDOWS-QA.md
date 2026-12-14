# Windows 版の動作確認と C リンク試験

配布用 ZIP とソースからのビルドを別々に検査できます。以下のコマンドは `tidal-kit` ディレクトリで実行します。検証結果を外部へ送信する処理はありません。

## MSVC で静的ライブラリを確認する

Visual Studio の x64 Developer Command Prompt で、展開した SDK のルートから実行します。

```bat
python -I tests/c_starters.py --prefix dist/windows-x64
```

Counter と Queue を一時ディレクトリに生成し、各 README と同じ `cl` コマンドでビルドします。テスト、UTF-8 の出力、Queue のコンソール表示を検査します。[Windows Server 2025 での実行記録](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437)

Zig 0.14.1 が自動で同梱する `compiler_rt.obj` の例外処理用セクションに、MSVC が必要とする COMDAT のシンボルがなく、リンクが `LNK1143` で停止するケースがありました。2.0.0 の Windows 版は同じ Zig のランタイムを関数単位のセクション分割なしでビルドし、`tidal_static.lib` に 1 度だけ収めています。古い静的ライブラリをコピーしたプロジェクトでは、SDK 内のファイルと照合してください。

## 標準入出力をリダイレクトする場合

Windows で `controlling_tty = true` を指定すると、すでに接続されているコンソールの `CONIN$` と `CONOUT$` を専用ハンドルで開きます。標準ハンドルの差し替えやコンソールの新規作成は行いません。コンソールに接続していない場合は `NotATerminal` になります。Windows の `inline_rows` は引き続き非対応です。代替画面の全画面表示を使ってください。

同じコンソールの入力モードと出力コードページは他のプロセスにも影響します。対話中はコンソールを単独で使い、別の読み手を同時に動かさないでください。専用ハンドルの利用中は入力レコードを 1 件ずつ読み、確定キーより後のレコードは次の読み手に残します。

スキャンコード 1 の `VK_ESCAPE` は、修飾キーを保持したまま即座に処理します。Esc の直後に入力した文字は別のキーとして扱います。スキャンコードのない ESC は、転送された VT シーケンスの先頭かどうかを判定するため、短時間待ちます。

## ホイールの移動量

Win32 の [MOUSE_EVENT_RECORD](https://learn.microsoft.com/windows/console/mouse-event-record-str) は `dwButtonState` 上位 16 ビットの符号で方向を示します。[コンソールホスト](https://github.com/microsoft/terminal/blob/8ca70c978e5d08341afb62843bb20520cf04c900/src/interactivity/win32/windowio.cpp#L826-L833) がそのまま渡す [縦](https://learn.microsoft.com/windows/win32/inputdev/wm-mousewheel)・[横](https://learn.microsoft.com/windows/win32/inputdev/wm-mousehwheel) の移動量を軸別に加算し、120 ごとに 1 ステップ送ります。0 は無視します。1 レコードにつき最大 16 ステップで、後続のキーを先に処理することはありません。

Microsoft の [SGR 変換処理](https://github.com/microsoft/terminal/blob/8ca70c978e5d08341afb62843bb20520cf04c900/src/terminal/parser/InputStateMachineEngine.cpp#L883-L913) が使う [±128](https://github.com/microsoft/terminal/blob/8ca70c978e5d08341afb62843bb20520cf04c900/src/terminal/parser/InputStateMachineEngine.hpp#L35-L37) はちょうど 1 ステップと見なします。±1 は高精度入力として加算するため、方向だけを ±1 で送るホストではスクロールが遅くなります。VT シーケンスが直接届く場合は従来どおりです。

ポインターが別のセルに移ったとき、ボタンや修飾キーの状態が変わったとき、キー入力、フォーカス喪失、リサイズ時には端数を破棄します。

## 貼り付けの終了通知が届かないとき

Zig の `.standalone = true` では、入力が 500 ms 以上止まってから Ctrl+C を単独で押すと、未完の貼り付けを中止できます。エディタは編集中の内容を保持し、終了通知まで後続の入力を無視します。転送が止まり、終了通知が届かない場合は、さらに 500 ms 以上待ってから Ctrl+C を単独で押してください。`Input resumed` が表示されたら編集を続けられます。`pasteRecovery` を実装していないアプリは最初の操作で終了します。

この操作には、Ctrl を押した状態の C キーの入力レコードが必要です。`VK_PACKET` で転送された制御文字や、他のキーとまとめて届いた Ctrl+C は貼り付け内容として扱います。無入力時間だけで通常キーに戻ることはありません。組み込み時の既定の動作は変わりません。

## 専用コンソールでの自動検査

ソースから Windows x64 で確認するには、プロジェクトのルートで次を実行します。

```powershell
zig build apps native -Doptimize=ReleaseSafe
py -3 tests/platform_console.py --prefix zig-out
```

検査用の子プロセスだけが独立したコンソールを作成します。Wine 10 と Windows 版 Python 3.12.10 を専用の Xvfb 上で使い、次の操作と終了後のモード、カーソル、文字属性、出力コードページの復元を確認しました。

| 対象 | 確認項目 |
| --- | --- |
| Compose | 入力パイプを空のまま開き、日本語と絵文字をコンソールから入力。Ctrl+S の後に標準出力へ UTF-8 の本文だけを返し、次のキーがコンソールに残ること |
| Choose | パイプで渡した候補から下矢印と Enter で「東京」を選択。Esc では出力なし |
| Jobs | `--tsv` でパイプから 2 行を読み、選んだ ID だけを出力。サンプルでは −60、フォーカス喪失と復帰、−30 を 6 回、−240、Enter の順に送り、`#000010` を確認 |
| Changes | パイプでパッチを読み、標準出力がコンソールなら対話を開始して q で終了 |
| Worker | 標準入力に通常ファイルを指定。Enter で開始し、標準出力の SHA-256 が Python の計算結果と一致 |
| DLL | 未接続時の拒否、二重起動の拒否、開閉 8 回での標準ハンドル保持と設定復元 |

DLL の検査には `bin/tidal.dll` が必要です。Wine 10 では `GetProcessHandleCount` が 0 を返すため、実際のハンドル数の比較は Windows 実機で確認してください。Wine では一部の VT 命令が画面バッファに文字列として残るため、Windows Terminal 上での代替画面や表示位置の目視確認も別途必要です。

## 2.0.0 の Windows プレビュー版で確認した範囲

検証用の Windows x64 バイナリを Linux 上の Wine 10 で起動しました。Windows 実機、物理キーボード、IME での確認は残っています。各テストは [Windows Terminal での確認](#windows-terminal-で手動確認する) と組み合わせてください。

独立した 80 × 25 の仮想コンソールで、Commands の検索と配色変更、Inspect の境界線移動とヘルプ、画像一覧での選択も確認しました。Wine がコンソールバッファに残した制御文字を含む出力を取り出し、[libvterm](VTERM.md) で 11 場面の表示内容を再検査しました。画像一覧ではキーボードで 2 枚目に印を付けてから End で 3 枚目に移り、Enter で 2 枚目だけが NUL 区切りで出ることを確認しました。これは個別の測定で、Windows のフォントや GPU の描画は対象外です。

| 対象 | 確認した範囲 |
| --- | --- |
| コマンド | [検査ツール](../tools/verify.py)で全 24 本の `-h` と `--help`、非対話出力 18 件を確認。別に Windows 版 Python 3.12.10 でログ、CSV、画像、曲線、配色などの非対話試験 42 件に合格。POSIX 端末が必要な試験は除外 |
| C11 | インポートライブラリ、DLL 直接リンク、静的リンクの 25 本を実行。うち [9 分野](../tests/portable_outputs.py)の描画と編集の出力は共有・静的の各 60,015 バイトが Linux x64 と一致。追加で [Queue](../examples/test_queue.c) と [Counter](../examples/test_counter.c) の操作試験が通り、ヘルプとスナップショットも改行コードを揃えると一致。CP437 のコンソールに出した「東京」を UTF-16 で読み戻し、コードページの保持も確認 |
| Rust 1.74.0 | `pixels` 有効。DLL 版と静的版のそれぞれで 42 本の実行ファイル、258 件に合格 |
| Go 1.24.4 | `tidal_pixels` 有効。DLL 版と静的版のそれぞれでバインディング 248 件、6 作例 31 件に合格。Compose 内のサブテスト 3 件を別に数えると 282 件 |
| Python 3.12.10 | 配布用 wheel を仮想環境にオフラインで導入。282 件が通過し、POSIX 端末などを使う 8 件を除外。Counter と Snippets、画像プレビュー、端末がない状態での `-i` の拒否を確認 |

Windows の仮想環境では `DETACHED_PROCESS` で起動したランチャーが次の Python プロセスにコンソールを割り当てる場合があります。端末なしの試験では、実際にプレビューを開くテスト用子プロセスでコンソールがないことを確かめます。端末ありの試験では専用コンソールを新しく作ります。どちらも親プロセスのコンソールを変更しません。

これらは Linux でのクロスビルドです。C と cgo は Zig 0.14.1 の `zig cc` および MinGW-w64 GCC 14（POSIX スレッド版）、Rust は `x86_64-pc-windows-msvc` の標準ライブラリと `rust-lld`、テスト用の CRT とインポートライブラリを使いました。Visual Studio でのビルドと実行は別に確認が必要です。

### Windows の静的リンク

`tidal_static.lib` は端末用、画像用、コンパイラのランタイムの 3 つのオブジェクトを収めています。端末と画像の両方を使うときも、MinGW-w64 のリンカーが同じランタイムを二重に取り込まずに済みます。GCC 14 でビルドした Counter では画像用のシンボルが取り込まれていないことを確認しました。MSVC は `kernel32.lib ntdll.lib`、MinGW-w64 GCC は `-lntdll` をアーカイブの後ろに指定します。

Visual Studio の x64 開発者コマンドプロンプトで次の手順を実行すると、生成された [C の手順](C.ja.md)に従って Counter と Queue をビルドします。リダイレクトしたプレビューと専用コンソールの両方を使います。

```bat
python -I tests/c_starters.py
```

ソースからの場合は `zig build native-static -Doptimize=ReleaseSafe` を実行して `--prefix zig-out` を付けます。

### コンソールと入力の検証履歴

開発中の検証では Win32 コンソールを 39 回起動しました。内訳は [同梱の検査](../tests/platform_console.py) 3 件、アプリの操作 24 件、Compose の単語選択 12 件です。

[Jobs](JOBS.md) の TSV 入力診断を変更した後、コードページ 437 と 65001 でそれぞれ End・Enter による `#100000` の出力、Esc による取り消しと端末復元を再検査しました。通常・UTF-8・10 万行の 3 種類のスナップショットと、入力エラーの 12 件で終了コード、標準出力、標準エラーが Linux x64 と一致しました。10 万行目の ID や名前と状態の不正な UTF-8 を含めて確認しています。

Compose では「東京　大阪」の区切りを全角空白・改行禁止空白・細い空白の 3 種に変え、Ctrl+Shift+左で「大阪」だけを選択して「京都」に置き換えました。コードページ 437 と 65001 の両方で、入力をまとめた場合と再描画を挟んだ場合に、保存した文字列と終了後のコンソール設定が期待どおりでした。画面の一部は VT カーソル移動を再生して検査しました。

ほかに DLL を使う C クライアント 4 本、ワーカー通知 12,000 回、Linux 版との非対話出力 17 件（Studio の 3 サイズを含む）も検査しました。入力をリダイレクトした Hybrid は両環境で同じエラーを返しました。

### 開発中に行った個別の検査

Linux 上の Wine 10 で Windows x64 配布物の非対話出力 12 件を Linux x64 版とバイト単位で照合しました。Jobs の生成データと TSV 入力、Commands、左右差分のテキストと SVG、Worker の初期画面も含みます。`projects.exe` の 60 × 17 テキストと 84 × 20 SVG は掲載例と一致し、`compose.exe --snapshot` の 60 × 12 テキストは Linux 版と同じ 996 B でした。`logs.exe`、`stream.exe`、`changes.exe` は `--once` の出力を検査しました。

DLL を使う C11 の 4 本はグリッド、ピクセル、インポートライブラリ経由と DLL 直接リンクの ABI 試験です。後者 2 本は 98 シンボルを参照します。グリッド試験はコマンド検索と左右差分の操作も実行します。別途 C11 アプリから 71 列と 72 列を往復し、選択中の追加行を維持しました。テキストと ANSI の出力 13,065 B は Linux と一致しました。Wine 起動時にはデスクトップとデバイスのサービスに関する診断が出ました。Windows 実機のコンソール、マウス、日本語 IME と異常終了後の復帰は以下の手順で別途確認します。

専用の Win32 コンソールに UTF-16 のキー入力を送る試験も 8 件行いました。エディタでは新規ファイルと既存ファイルに日本語と繰り返しの絵文字を保存し、Ctrl+Q と Ctrl+C の計 4 通りで元の設定に戻ることを確認しました。既存ファイルはリンクをたどらず、再解析ポイントを拒否します。残りの 4 件では Compose で日本語の単独行と絵文字を含む行をコードページ 437 と 65001 で送信し、終了後の画面バッファを読み戻しました。UTF-16 の絵文字は保持されましたが、Wine の擬似端末では代替文字として表示されました。

新しいアプリの確認では Worker のハッシュ計算 14 件とキャンセル 3 件、Jobs、Commands、Changes を検査しました。DLL の通知は送信 4 スレッド、各 1,000 回を 3 セット実行しました。Wine では記録した端末出力と ANSI の再生結果を使っており、Windows Terminal の見た目は確認できていません。

さらに Projects でも 2 件確認しました。`invoic` を入力した後に複数行を貼り付けて拒否された状態で、Tab と Enter を続けて送る場合と、画面の更新後に送る場合の両方で確認画面は開きません。`e` を加えて修正すると開けました。`WriteConsoleInputW` を使用した試験で、物理キーボードやクリップボードの操作は未確認です。

画像表示の調整後、Commands、Studio の設定変更、Hybrid の一時停止と風の調整を個別の Win32 コンソールで再試験しました。3 件とも終了時に端末設定が復元されました。Studio の出力フレームも 813×457、711×463、937×539 の 3 サイズで Linux 版とバイト単位で一致しました。Windows の端末内での Kitty 画像表示や拡大時の見え方は未確認です。

Windows 向け Python 3.12.10 では、専用の仮想ディスプレイ（Xvfb）を用意した Wine 上で `tests/platform_console.py` をそのまま実行しました。分離した子プロセスの起動から `AllocConsole`、コードページ 437 での文字出力、`FreeConsole` まで通りました。仮想ディスプレイを使わずに実行すると、Wine ではアプリを起動する前の `SetConsoleOutputCP` が失敗しました。

## Windows x64 で配布用 ZIP を確認する

展開した ZIP と 64 ビットの Python 3.9 以降を使用します。

```powershell
python tools/verify.py --expect-host windows-x64 --terminal
```

`SHA256SUMS` と照合し、実行環境が Windows x64 であることを確認します。続いて Python から両方の DLL を読み込み、日本語を含む文字列の描画、差分、RGB24、PNG 復号、Studio のフレーム出力、ログ集計サンプル（logs） の `--once` を試します。

[コンソール試験](../tests/platform_console.py) は専用の Win32 コンソールを作り、エディタに UTF-16 の入力を送り、保存したファイルを検査します。Ctrl+Q と Ctrl+C の各終了経路で入力と出力のモード、コードページの復元を確認します。Compose の送信後は、コードページ 437 のまま日本語が Win32 の画面バッファに残ることも検査します。Windows Terminal 上のフォントや色、画像の見え方は別途目視で確認してください。

C の試験には Zig 0.14.1 を追加します。`ziglang` Python パッケージ、または PATH 上の `zig` を使用できます。

```powershell
python tests/link_clients.py --target windows-x64 --run --report windows-c-clients.json
```

[試験コード](../tests/link_clients.py) は一時ディレクトリにヘッダー、DLL、インポートライブラリをコピーし、次の 4 本をリンクして実行します。

| クライアント | 使用するファイル | 確認内容 |
| --- | --- | --- |
| `abi` | 両方の `.lib` | [ABI 1 の型と定数](../tests/compat.c)、299 関数への参照、両 ABI 番号 |
| `grid` | `tidal.lib` | 日本語の表示幅、再描画、サイズ変更 |
| `pixels` | `tidal_pixels.lib` | マスク合成、テキスト描画、RGB バッファ |
| `direct` | 両方の `.dll` | DLL のエクスポートに直接リンクし、`.lib` だけに残った関数を検出 |

299 関数の参照が解決することと、各関数があらゆる引数で正しく動作することは別の検査です。ここで実行する操作は上表の範囲です。

## Windows x64 でソースから確認する

```powershell
zig build apps native pixels wasm -Doptimize=ReleaseSafe
python tools/verify.py --build zig-out --expect-host windows-x64 --terminal
python tests/link_clients.py --target windows-x64 --prefix zig-out --run --report build-c-clients.json
python tests/portable_outputs.py --prefix zig-out
```

`--build` はビルド先を直接検査します。配布用 ZIP のチェックサム照合は行いません。Python パッケージ版 Zig では最初のコマンドの `zig` を `python -m ziglang` に置き換えます。 出力比較には Node.js 20 以降も使います。

## 他の OS から 4 ターゲットを検査する

`dist` を含む ZIP を展開し、以下を実行します。

```sh
python tests/link_clients.py --all-targets --report linked.json
```

Linux x64、Linux arm64、macOS arm64 向けに各 3 本、Windows x64 向けに 4 本、計 13 本をクロスリンクします。JSON の `execution` は全件 `not-run` になります。実行確認には各 OS 上で `--target` と `--run` を指定します。ホストと対象が一致しなければ実行を拒否します。

`--report` は全件成功時にホスト、Zig の版、リンクしたクライアント、実行の有無、ヘッダーとライブラリの SHA-256 を保存します。既存ファイルには上書きしません。実施済みの範囲は [検証記録](VERIFICATION.md)、その他の検査は [互換性テスト](COMPATIBILITY.md) を参照してください。

## Windows Terminal で手動確認する

自動試験の入力レコードでは IME の変換操作やクリップボードの経路を再現できません。Windows と端末のバージョン、フォント、IME 名、使用した貼り付け操作を記録してから、日本語入力のある環境で次を試します。

```powershell
$draft = Join-Path ([IO.Path]::GetTempPath()) ("tidal-" + [guid]::NewGuid() + ".txt")
$readOutputCp = 'import ctypes; print(ctypes.windll.kernel32.GetConsoleOutputCP())'
$before = python -c $readOutputCp
if (!$before -or $before -eq "0") { throw "No Win32 console" }
.\dist\windows-x64\bin\editor.exe $draft
```

1. IME で「うみ」を入力し、変換をキャンセルします。未確定の文字をすべて取り消し、本文が空のままか確認します。
2. もう一度「うみ」を「海」に変換し、確定します。本文に「海」が 1 文字だけ入り、余分な改行がないことを確認します。
3. IME をオフにし、別のアプリから `🌊` だけを OS のクリップボードにコピーします。端末の「貼り付け」操作で末尾に挿入します。左右の矢印キーで絵文字を往復し、カーソルが文字の途中で止まらないか確認します。
4. Ctrl+A、Ctrl+C で本文を [エディタ](EDITOR.md) 内にコピーします。End で選択を解き、Ctrl+V で内部のコピーを末尾に挿入します。端末がキーを横取りした場合はキー割り当ても記録してください。
5. Ctrl+S、Ctrl+Q で保存して終了します。下のコマンドで UTF-8 の保存結果と出力コードページを確認し、再度開きます。選択のない状態で Ctrl+C を押し、元の画面、カーソル、入力エコーが戻ることを確認します。

```powershell
$actual = [IO.File]::ReadAllBytes($draft)
$expected = [Text.Encoding]::UTF8.GetBytes("海🌊海🌊")
if ([Convert]::ToBase64String($actual) -cne [Convert]::ToBase64String($expected)) { throw "UTF-8 mismatch" }
if ((python -c $readOutputCp) -ne $before) { throw "Code page after Ctrl+Q" }
.\dist\windows-x64\bin\editor.exe $draft
if ((python -c $readOutputCp) -ne $before) { throw "Code page after Ctrl+C" }
```

[Studio](STUDIO.md) は `.\dist\windows-x64\bin\studio.exe --cells --eco` で開き、1、2、3 でシーンを切り替えながらウィンドウを縮小、拡大します。描画の残りや画面のずれがないか確認し、Q で終了します。これは文字セル表示の確認です。[Kitty の画像ストリーム試験](../tests/platform_images.py) は Linux と macOS の擬似端末で実行します。
