# Windows 版の動作確認と C リンク試験

配布用 ZIP とソースからのビルドを別々に検査できます。以下のコマンドは `tidal-kit` ディレクトリで実行します。検証結果を外部へ送信する処理はありません。

## Windows x64 で配布用 ZIP を確認する

展開した ZIP と 64 ビットの Python 3.9 以降を使用します。

```powershell
python tools/verify.py --expect-host windows-x64 --terminal
```

`SHA256SUMS` と照合し、実行環境が Windows x64 であることを確認します。続いて Python から両方の DLL を読み込み、日本語を含む文字列の描画、差分、RGB24、PNG 復号、Studio のフレーム出力、Monitor と Momus の `--once` を試します。

[コンソール試験](../tests/platform_console.py) は専用の Win32 コンソールを作り、エディタに UTF-16 の入力を送り、保存したファイルを検査します。Ctrl+Q と Ctrl+C の各終了経路で入力と出力のモード、コードページの復元を確認します。Windows Terminal 上のフォントや色、画像の見え方は別途目視で確認してください。

C の試験には Zig 0.14.1 を追加します。`ziglang` Python パッケージ、または PATH 上の `zig` を使用できます。

```powershell
python tests/link_clients.py --target windows-x64 --run --report windows-c-clients.json
```

[試験コード](../tests/link_clients.py) は一時ディレクトリにヘッダー、DLL、インポートライブラリをコピーし、次の 4 本をリンクして実行します。

| クライアント | 使用するファイル | 確認内容 |
| --- | --- | --- |
| `abi` | 両方の `.lib` | [ABI 1 の型と定数](../tests/compat.c)、49 関数への参照、両 ABI 番号 |
| `grid` | `tidal.lib` | 日本語の表示幅、再描画、サイズ変更 |
| `pixels` | `tidal_pixels.lib` | マスク合成、テキスト描画、RGB バッファ |
| `direct` | 両方の `.dll` | DLL のエクスポートに直接リンクし、`.lib` だけに残った関数を検出 |

49 関数の参照が解決することと、各関数があらゆる引数で正しく動作することは別の検査です。ここで実行する操作は上表の範囲です。

## Windows x64 でソースから確認する

```powershell
zig build apps native pixels -Doptimize=ReleaseSafe
python tools/verify.py --build zig-out --expect-host windows-x64 --terminal
python tests/link_clients.py --target windows-x64 --prefix zig-out --run --report build-c-clients.json
```

`--build` はビルド先を直接検査します。配布用 ZIP のチェックサム照合は行いません。Python パッケージ版 Zig では最初のコマンドの `zig` を `python -m ziglang` に置き換えます。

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
