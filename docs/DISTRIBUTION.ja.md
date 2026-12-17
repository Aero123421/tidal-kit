# 作ったアプリを渡す

[English](DISTRIBUTION.md) · [プロジェクト用コマンド](PROJECT-CLI.ja.md) · [テンプレート一覧](STARTERS.ja.md)

このソース版、またはそこから作ったフル SDK のルートで実行します。必要なのは Python 3.9 以降と[使う言語の開発環境](DOCTOR.ja.md)です。Windows では `./tidal` を `python tidal` と読み替えてください。公開済みの v2.0.0 ZIP にはこのコマンドはありません。[npm 版のコマンド](../bindings/js/README.ja.md)は別に用意しています。

## ファイルビューアを作って渡す

Node.js 20 以降と npm を使います。依存関係はオフラインで準備できます。言語とテンプレートを画面で選ぶ場合は、先頭のコマンドを `./tidal new viewer` にして、`js`、`dashboard` の順に選びます。

```sh
./tidal new js viewer
./tidal test viewer
./tidal inspect viewer --size 36 8
./tidal build viewer
node viewer/dist/viewer-node/main.js --preview 36 8
./tidal package viewer
./tidal verify viewer/dist/viewer-node.zip
```

2 つのプレビューに同じ内容が表示されます。渡すのは `viewer/dist` にできる `viewer-node.zip` と `viewer-node.zip.sha256` です。

受け取った人は ZIP を展開し、`viewer-node` の中で `node main.js` を実行するとビューア自身のソースを読めます。別のファイルを開くには `node main.js /path/to/file` を使います。**End** で末尾に移動し、**q** で終了します。必要なのは Node.js だけです。

## 受け取る側の環境

| 開発言語 | 同梱するもの | 展開先での起動方法 |
| --- | --- | --- |
| Zig、Rust、Go、C | 対象環境用の実行ファイルとライセンス類 | Unix は `./my-app`、Windows は `.\my-app.exe` |
| Python | スクリプト、型情報、コアと描画用の共有ライブラリ | 対応環境の Python 3.9 以降で、例として `python3 snippets.py` |
| JavaScript | ソース、実行用モジュール、Wasm | Node.js 20 以降で `node main.js` |
| TypeScript | 変換済みの JavaScript、起動スクリプト、実行用モジュール、Wasm | Node.js 20 以降で `node run.mjs` |

ネイティブ実行ファイルには Tidal が静的にリンクされます。OS とシステムライブラリには互換性が必要です。ライセンス類も一緒に配布してください。Unix では `unzip` など、実行権限を保持できる方法で展開します。Python は pip、Node.js は npm を受け取り側で実行せずに済みます。

新しい TS プロジェクトは作成者の環境で Node.js の型除去機能、またはプロジェクト内か PATH 上の TypeScript 5.5 以降を使います。型除去だけでは型を検査しません。配布前に TypeScript を用意して `npm run typecheck` を実行してください。旧形式の起動スクリプトは `main.mts` を同梱するため、受け取り側にも型除去が有効な Node.js 22.18 以降が必要です。

## 同梱するファイルを選ぶ

`build` はその場で起動できるディレクトリを作ります。`package` は改めてビルドし、ZIP とそのチェックサムを作ります。どちらも元の構成を保った信頼できるプロジェクトで使います。同じ出力がある場合は停止します。再度作るときは `--out` で出力先の親ディレクトリを変えるか、`--name` で別名を付けます。

```sh
./tidal package viewer --name reader --out builds/1.1 --include README.md --json
```

この例では、コマンドを実行した場所から見て `builds/1.1/reader-node.zip` に出力します。`--json` を付けると、標準出力にパス、対象環境、必要なランタイム、起動引数、SHA-256 が返ります。コンパイラのログは標準エラー出力に出ます。ZIP 内の `tidal-app.json` にも、展開先での起動引数と各ファイルの SHA-256 が入っています。

既定では実行に使うファイルとライセンス類を選びます。自作のモジュール、画像、自分のライセンスなどは `--include` にプロジェクトからの相対パスを 1 件ずつ指定します。ディレクトリ、シンボリックリンク、親への移動、隠しファイル、名前の衝突は拒否します。配布前にはファイル一覧と、ソースや埋め込みデータに秘密情報が含まれていないかを確認してください。スクリプトは受け取り側でも読めます。npm の実行時依存を増やした場合やビルド構成を変えた場合は、各言語の配布ツールを使ってください。

## 別の OS や CPU で動かす

対象名は `linux-x64`、`linux-arm64`、`macos-arm64`、`windows-x64` です。

- Zig 0.14.1 では `./tidal new zig picker` の後に `./tidal package picker --target linux-arm64` と指定できます。
- C は通常、手元の C コンパイラを使います。別環境向けには Zig 0.14.1 と対象 SDK が必要です。Python は対象環境用の共有ライブラリを選びます。どちらも `dist/<対象名>` を参照し、`--prefix /path/to/target-sdk` でも指定できます。ヘッダーと Python バインディングは同じ版を使ってください。
- フル SDK で `./tidal new rust picker --portable` または `./tidal new go picker --portable` とすると、4 環境分のライブラリを含むプロジェクトを共有できます。通常は手元の環境用だけを同梱します。Rust は各環境でビルドします。
- Go の `--portable` 版なら `./tidal package picker --target windows-x64` で、Zig 0.14.1 を cgo のクロスコンパイラとして使えます。Linux x64 と ARM64 も選べます。GOOS、GOARCH、CGO_ENABLED、CC の設定はビルドする子プロセスにのみ適用します。macOS 向けには Apple SDK が入った Apple Silicon Mac を使います。手元の環境用には `--target` を省略すると通常の C コンパイラを使います。
- JS と TS は共通の `-node` 版を配布できます。`--target` は不要です。

ソース版で 4 環境分のライブラリを用意するには[配布用ビルド手順](../CONTRIBUTING.md#rehearse-a-release)を参照してください。別環境向けのビルドが通ったら、配布先でも起動、入力、表示、終了後の端末復帰を確認してください。

## 既存のアプリに導入する

SDK のルートから `./tidal vendor 言語 /path/to/project` を実行します。既存プロジェクトに依存ファイルを配置し、プロジェクト側で実行するコマンドを表示します。設定ファイルには手を加えません。配置先がすでにあるときは停止します。自動化には `--json` を使えます。

| 言語 | 配置先 | 次の操作 |
| --- | --- | --- |
| `zig` | `third_party/tidal` | [build.zig.zon](EMBED.md) にローカル依存を追加 |
| `rust` | `third_party/tidal` | `cargo add --offline --path ./third_party/tidal` |
| `go` | `third_party/tidal` | 表示された `go mod edit` を実行し、インポートを追加。必要なら `go mod vendor` で更新 |
| `c` | `third_party/tidal` | このディレクトリを `CMAKE_PREFIX_PATH` に指定して [TidalKit::tidal](C-INSTALL.md) をリンク |
| `python` | スクリプトと同じ階層の `tidal` | `from tidal import App, TestScreen` |
| `js`、`ts` | `third_party/tidal` | 表示された npm コマンドでオフラインインストール |

Rust と Go は [`--portable`](PORTABLE-DEPS.md) で 4 環境分をまとめられます。1 環境に絞る場合は `--target`、特定のビルドを使う場合は `--prefix` を指定できます。Git で共有する際は付属の `.gitignore` を残し、親の設定でライブラリや Wasm が除外されていないかを確認してください。

## ダウンロードを検証する

信頼できる SDK の `./tidal verify FILE` で隣の `FILE.sha256` と照合します。Linux ならダウンロード先で `sha256sum -c FILE.sha256` も使えます。付属のチェックサムは転送中の破損を検出できます。両方を同時に置き換えられた場合の検出には独立した照合元が必要です。

信頼できる別経路で SHA-256 を受け取ったら `./tidal verify FILE --sha256 "$DIGEST"` を使います。この場合、付属ファイルは不要です。[配布物一式](RELEASE-INTEGRITY.md)のディレクトリを指定した場合は、その中の `SHA256SUMS` の SHA-256 を渡します。どちらの検査でもアプリは起動しません。
