# オフラインでアプリのひな形を作る

[English](STARTERS.md) · [7言語共通の開発コマンド](PROJECT-CLI.ja.md) · [開発環境の確認](DOCTOR.ja.md) · [端末を使わずにテストする](TEST-SCREEN.md) · [オフライン検索](MANUAL.ja.md)

作りたいアプリを選び、SDK のルートで POSIX シェルからコマンドを実行します。出力先には既存の親ディレクトリの下にある**未使用の名前**を指定してください。生成された `README.md` に実行方法と編集箇所が載っています。

| 作りたいもの | 手順 | 編集するファイル |
| --- | --- | --- |
| 検索できるプロジェクト一覧 | [Zig](#zig-でプロジェクトを確認するアプリを作る) | `main.zig` |
| ファイルビューアまたはカラーピッカー | [JavaScript または TypeScript](#javascript-または-typescript-で始める) | `main.js` または `main.mts` |
| カウンター、印刷キュー、下書きエディタ | [C または Python](#c-または-python-で始める) | `counter.c`、`queue.c`、`counter.py`、`snippets.py` |
| 選んだプロジェクトを出力するアプリ | [Rust または Go](#rust-または-go-で始める) | `src/main.rs` または `main.go` |

## Zig でプロジェクトを確認するアプリを作る

**Zig 0.14.1** を用意し、ソースツリー、展開したフル SDK ZIP、[Zig 専用アーカイブ](../starter/README.md)のいずれかを使います。Zig 0.17.1 を使う場合は[ネイティブアダプター](../bindings/zig17/README.md)を参照してください。

```sh
zig build new -- my-app --template projects
(cd my-app && zig build test && zig build run -- --snapshot 60 17)
```

`my-app` で `zig build run` を実行します。`invoice` と入力して **Invoice export** を探します。Enter で確認画面を開き、もう一度 Enter を押すと完了になり、ボタンが **Reopen** に変わります。Esc で検索を解除し、Ctrl+Q で変更を破棄して終了します。

幅を 60 列未満にすると、詳細が一覧の下に移ります。36 列 × 8 行でも次の作業を最後まで読んで、確認画面を開けます。[操作例](tour.svg)を再生するか、`zig build run -- --svg 84 20 > preview.svg` で[静止画](projects.svg)を出力してみてください。

### 最初の変更を試す

1. `main.zig` の `projects` 配列で **Invoice export** を探し、`.percent` を `50` から `75` に変えます。
2. `zig build test` を実行します。検索のテストはまだ `In progress  50%` を期待しているので失敗します。
3. 該当する 2 か所を `In progress  75%` に直します。`zig build test install` で両方のレイアウトを検証し、実行ファイルを `zig-out/bin/` にインストールします。

[Projects](../examples/projects.zig) を自分のデータで使うときは、名前と選択リストの作業領域を実行中ずっと保持します。プレビューには `self.search.selected()` を使います。`Projects.dispatch` で `self.search.confirmable()` を呼ぶと、確定できる場合に元の配列の添字が得られます。貼り付けが拒否された直後や更新前の検索結果をクリックした場合は `null` になることがあります。

テーマを `theme.zig` に分けたら、生成された `build.zig.zon` の `.paths` に `"theme.zig"` を追加します。`"src"` のようにディレクトリ単位で指定することもできます。一覧にないファイルは、手元ではビルドできても `zig fetch` で取得したパッケージには含まれません。

### 読み取り専用の SDK を使う

SDK が共有ディレクトリにある場合は、Zig のローカルキャッシュとプロジェクトを自分の作業場所に置きます。SDK のルートから、まだ存在しないプロジェクト名を指定してください。

```sh
zig build --cache-dir "$HOME/.cache/tidal-new" new -- "$HOME/my-app" --template projects
cd "$HOME/my-app"
zig build test
```

`main.zig` とアプリに同梱する Tidal のソースには、通常のファイル作成時と同じ権限が適用されます。共有 SDK を変更せずにアプリを編集できます。

読み込めないソースやシンボリックリンクが見つかった場合は、表示されたパスのファイルをアーカイブから戻し、同じプロジェクト名でもう一度実行します。この検査は作成先のディレクトリを作る前に行います。

### ほかの Zig のひな形を選ぶ

| SDK のルートで実行するコマンド | 試す操作 |
| --- | --- |
| `zig build new -- my-counter` | 既定の[カウンター](../starter/main.zig)は Enter または左クリックで加算し、Esc で終了します。 |
| `zig build new -- queue --template jobs` | [Jobs](JOBS.md) では End で 10 万件の末尾に移動し、Enter で ID を出力します。 |
| `zig build new -- notes --template compose` | [Compose](TEXTAREA.md) では Enter で改行し、Ctrl+S で下書きを出力します。Esc で取り消します。 |
| `zig build new -- --help` | ひな形の一覧と使い方を表示します。 |

`vendor/tidal` をアプリと一緒に保存します。更新するには、ルートに `build.zig` がある互換 Zig SDK を展開してこのディレクトリを置き換え、`zig build test install` を再実行します。実行ファイル名は生成された[ビルド設定](../starter/build.zig)の `app_name` で変更できます。

Linux または macOS のフォアグラウンド端末で、生成した Jobs のディレクトリから次の例を実行します。Enter で選択した ID を出力し、Esc でキャンセルすると変数は空になります。

```sh
zig build install
if picked=$(printf 'ci.84\tBuild\tready\n' | ./zig-out/bin/jobs --tsv) && [ -n "$picked" ]; then
    printf 'Picked %s\n' "$picked"
fi
```

Bash には組み込みコマンドの `jobs` があるため、実行ファイルのパスを指定します。`PATH` に追加して名前で呼び出す場合は、`build.zig` の `app_name` を `"pick-ci"` に変えて `zig build install` を再実行します。`./zig-out/bin/pick-ci --help` で新しい名前を確認できます。

## JavaScript または TypeScript で始める

Node.js 20 以降と npm を用意し、フル SDK または `bindings/js` に両方の Wasm ファイルがあるソースツリーを使います。パッケージは `vendor/tidal-kit` にコピーされます。このディレクトリと生成された `.gitignore` を一緒にバージョン管理してください。

### JavaScript のファイルビューア

```sh
node bindings/js/cli.js init my-viewer
(cd my-viewer && npm install --offline --ignore-scripts --no-audit --no-fund && npm test)
```

`my-viewer` で `npm start` を実行すると`dashboard` テンプレート自身のソースが開きます。`node main.js FILE` では 4 GiB までのローカルファイルを開けます。End で最終行へ移動し、? でヘルプを開き、q で終了します。

このチェックアウトでは、24 列 × 6 行で Home、↓ の順に押して `00000004` の行を選んでみてください。80 列まで広げると、そのバイトを含む行の先頭は `00000000` になります。24 列に戻すと、選択マークは `00000004` に戻ります。読み込むのは表示中の行だけです。明るい背景を試すには `main.js` の `name: basename(path)` の横に `preset: "paper"` を追加します。

別のひな形を選ぶには、新しいディレクトリ名の後に `--pixels`（描画）、`--agent`（スクリーンショットの確認）、`--session`（会話履歴）、`--embed`（画像へのメモ）のいずれかを付けます。

### TypeScript のカラーピッカー

`palette` テンプレートには、型の除去が有効な Node.js 22.18 以降を使います。Node.js 20 以降と PATH 上の TypeScript 5.5 以降（`tsc`）の組み合わせでも実行できます。

```sh
node bindings/js/cli.js init my-palette --typescript
(cd my-palette && npm install --offline --ignore-scripts --no-audit --no-fund && npm test)
```

`my-palette` で `npm start` を実行します。`coral` と入力して Enter を押すと `#ff8866` が出力されます。Esc で取り消します。既存のアプリに組み込む場合は [Node パッケージ](../bindings/js/README.ja.md)、[React](../bindings/react/README.ja.md)、[Solid](../bindings/solid/README.ja.md) を参照してください。

## ネイティブ SDK を選ぶ

**C、Python、Rust、Go** の例では Python 3.9 以降とフル SDK ZIP を使います。生成ツールはまず `dist/<target>` を調べます。手元の環境用のコアライブラリが `dist/` にない場合だけ `zig-out` を探します。Windows では `python` を使い、コンパイラとシェルの設定は[開発環境の確認](DOCTOR.ja.md)に従ってください。

**ソースからビルドする場合**は Zig 0.14.1 を使います。C、Rust、Go には `zig build native-static -Doptimize=ReleaseSafe`、Python には `zig build native pixels -Doptimize=ReleaseSafe` を実行します。`dist/` に古い SDK が残っていても今回のビルドを使うには、環境確認と生成の両方に `--prefix zig-out` を付けます。

既存のプロジェクトに依存ファイルだけを追加するには、`tools/new.py` で `--template NAME` の代わりに `--library` を使います。別の環境向けに準備するには、その環境用の SDK を用意し、`--target` に `linux-x64`、`linux-arm64`、`macos-arm64`、`windows-x64` のいずれかを指定します。ビルドとテストは対象環境で行ってください。

## Python で下書きを編集する

フル SDK を展開したディレクトリで実行します。ソースからビルドした場合は、[SDK の選び方](#ネイティブ-sdk-を選ぶ)を確認してください。

```sh
python3 tools/doctor.py python --template snippets
python3 tools/new.py python my-notes --template snippets
(cd my-notes && python3 -m unittest test_snippets && python3 snippets.py --snapshot)
```

端末で `python3 my-notes/snippets.py` を起動し、`meeting` と入力して Enter で議事録のひな形を挿入します。**No matches** と出たら Ctrl+U で検索語だけを消せます。**Clear** は下書きを消す前の確認を開きます。編集して Ctrl+S を押すと、端末を元に戻してから下書きを標準出力に書き出します。Esc で取り消せます。

## C または Python で始める

どちらかのカウンターを選びます。C には C11 対応のコンパイラとリンカー、Python には `ctypes` が使える 64 ビット版が必要です。ソースツリーを使う場合は[ローカルビルドの手順](#ネイティブ-sdk-を選ぶ)を参照してください。

```sh
python3 tools/doctor.py c --template counter
python3 tools/new.py c my-c-app
(cd my-c-app && cc -std=c11 -Wall -Wextra -Isdk/include counter.c sdk/lib/libtidal_static.a -o counter && ./counter --snapshot)
```

```sh
python3 tools/doctor.py python --template counter
python3 tools/new.py python my-python-app
(cd my-python-app && python3 -m unittest test_counter && python3 counter.py --snapshot)
```

アプリのディレクトリで `./counter` または `python3 counter.py` を実行します。Enter または左クリックで加算し、Esc で終了します。生成された `.gitignore` とともに、C では `sdk/`、Python では `tidal/` を保存します。

複数の部品を使う場合は、[C の印刷キュー](C.ja.md)には `--template queue`、[Python の下書きエディタ](PYTHON.md#アプリのひな形を作る)には `--template snippets` を指定します。

## Rust または Go で始める

Rust 1.74 以降と Cargo、リンカー、または Go 1.20 以降と cgo、C コンパイラを用意します。ソースツリーでは[ローカルビルドの手順](#ネイティブ-sdk-を選ぶ)、Windows x64 では [PowerShell の手順](INSTALL-NATIVE.md#generate-a-movable-app)を参照してください。

```sh
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust rust-queue --template projects
(cd rust-queue && cargo test --offline && cargo run --offline -- --snapshot)
```

```sh
export CGO_ENABLED=1
python3 tools/doctor.py go --template projects
python3 tools/new.py go go-queue --template projects
(cd go-queue && GOWORK=off go test ./... && GOWORK=off go run . --snapshot)
```

アプリのディレクトリで `cargo run --offline` または `GOWORK=off go run .` を実行します。`release` と入力して Enter を押すと選択結果が出力されます。確認画面を先に開くには **Review** をクリックするか、Tab、Enter の順に押します。Esc で確認画面を閉じます。

どちらも `counter`（既定）、`jobs`、`compose` を選べます。`sdk/` はアプリと一緒に保存します。単独のパッケージを使う場合は[ネイティブ版の導入手順](INSTALL-NATIVE.md#choose-a-package)を参照してください。

### 親のワークスペース内で試す

- **Rust**　アプリの `Cargo.toml` に空の `[workspace]` があります。v2.0.0 のひな形にこの行がなければ末尾に追記します。親の `members = ["tools/*"]` がアプリの `tools/queue` にも一致する場合、独立して使うには親の `workspace.exclude` に `"tools/queue"` を追加します。親に参加するには、アプリ側の `[workspace]` を削除し、親の `workspace.members` にパスが含まれるようにします。
- **Go**　上記の `GOWORK=off` はコマンドごとに親の `go.work` を無視します。開発版の Windows 用手順では `cmd.exe` の子プロセス内だけに設定します。親に参加させるには、ワークスペースのルートで `go work use ./go-queue` を実行してください。パスはアプリの場所に合わせます。以後はアプリ内で `go test ./...` と `go run .` を使えます。複数のモジュールが `replace` で別々の SDK を指定している場合、親の `go.work` の `replace` で一つに揃えるか、引き続き `GOWORK=off` を使います。
