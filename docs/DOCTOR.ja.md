# アプリを作る前に開発環境を確認する

[English](DOCTOR.md)

このソース版または対応するフル SDK の `./tidal doctor js` では、作成、テスト、プレビュー、配布を順番に試せるコマンドを表示します。Rust と Go のプロジェクトを共有するときは `./tidal doctor rust go --portable` で 4 環境分のライブラリを確認できます。JSON 出力の `project_commands` にランチャー用、`commands` に各言語のツール用のコマンドが入ります。Windows では `python tidal` を使います。

ソースツリーまたは展開したフル SDK のルートで、Python 3.9 以降を使って[環境を確認](../tools/doctor.py)します。使いたい言語とひな形を指定すると、アプリを作り、端末を開かずに試す手順が表示されます。各手順は SDK のルートから始めます。出力先には既存の親ディレクトリの下にある未使用の名前を指定します。

```sh
python3 tools/doctor.py c python
python3 tools/doctor.py --template snippets
python3 tools/doctor.py rust go --template jobs
python3 tools/doctor.py --json
```

引数なしなら 7 言語すべて、`--template` だけならそのひな形がある言語を調べます。`c --template snippets` のように対応しない組み合わせを明示すると `blocked` になります。各行の先頭が**環境確認の既定値**です。別のコマンド `tools/new.py` で生成する場合、対応する 4 言語すべてで既定値は `counter` です。

フル SDK の ZIP を展開した場合は、`--prefix` を省略すると `dist/<target>` にあるライブラリを使えます。ソースツリーで `zig build native-static` を実行済みなら、次のように手元のビルドを指定して確認できます。

```sh
python3 tools/doctor.py rust go --template jobs --prefix zig-out --json
```

Rust、Go、C、Python では `--prefix` でビルド済みのネイティブ SDK のディレクトリを指定できます。相対パスの基準は現在のディレクトリです。表示される `tools/new.py` のコマンドにも同じ場所が絶対パスで入ります。必要なライブラリがない場合や互換性がない場合は、別の場所を探さずに `blocked` を返します。Zig、JavaScript、TypeScript を一緒に指定しても、これらの言語の確認方法は変わりません。

| 言語 | ひな形 | 必要な環境 |
| --- | --- | --- |
| [Zig](STARTERS.ja.md) | `projects`、`counter`、`jobs`、`compose` | PATH 上の Zig 0.14.1。[Zig 専用パッケージ](../starter/README.md)は Python なしで使えます。[Zig 0.17.1 用アダプター](../bindings/zig17/README.md)は別の手順です。 |
| [Rust](RUST.md) | `projects`、`counter`、`jobs`、`compose` | Rust 1.74 以降、Cargo、ホスト用のリンク環境。Windows x64 では MSVC と Windows SDK を使います。 |
| [Go](GO.md) | `projects`、`counter`、`jobs`、`compose` | Go 1.20 以降、ホストに合う `GOOS` と `GOARCH`、`CGO_ENABLED=1`、C コンパイラとリンカー。 |
| [C](C.ja.md) | `counter`、`queue` | C11 コンパイラとリンカー。Linux と macOS では `cc` と `ld`、Windows では Visual Studio の x64 開発者コマンドプロンプトで `cl`、`link`、Windows SDK を使います。 |
| [Python](PYTHON.md) | `counter`、`snippets` | `ctypes` が使える 64 ビット版 Python 3.9 以降。ローカルパッケージをコピーするので pip は不要です。 |
| JavaScript（`js`） | `dashboard`、`pixels`、`agent`、`session`、`embed` | Node.js 20 以降と npm。[ローカルパッケージ](../bindings/js/README.ja.md)と Wasm は SDK に含まれます。 |
| TypeScript（`ts`） | `palette` | JavaScript の要件に加えて、型の除去が有効な Node.js、または PATH 上の `tsc` 5.5 以降。 |

Windows x64 では `python` を使います。次の PowerShell の例では Go 用の C コンパイラとリンカーに Zig 0.14.1 を使います。PATH に x64 MinGW-w64 GCC がある場合は `$env:CC = 'gcc'` も使えます。

```powershell
python tools/doctor.py python --template snippets
python tools/doctor.py rust --template projects
$env:CGO_ENABLED = '1'
$env:CC = 'zig cc -target x86_64-windows-gnu'
python tools/doctor.py go --template projects
```

## 結果の読み方

| 結果 | 次の手順 |
| --- | --- |
| `ready` | 表示されたコマンドを実行します。C ではコンパイル後にプレーンテキストの表示、Python では同梱テストと表示を確認します。 |
| `build` | 先に表示された Zig 0.14.1 のビルドを実行します。Rust、Go、C は `native-static` を共用し、Python には `native pixels` を使います。対応するフル SDK にはビルド済みのライブラリがあります。 |
| `blocked` | 表示された問題を直して再確認します。言語ごとに結果が出ます。 |

CI では `--json` を使います。出力には `host` と、言語をキーに持つ `checks` があり、言語ごとに `status`、`details`、`commands` が入ります。ローカルパスを含む場合があります。終了コードは全件が `ready` または `build` なら 0、1 件でも `blocked` なら 1、引数の誤りは 2 です。ビルド済みのライブラリが必要な場合は `status == "ready"` も確認します。

開発版では、生成した Rust アプリは独立した Cargo ワークスペースになります。Go のコマンドは実行中だけ `GOWORK=off` を設定します。[親のワークスペースに参加させる手順](STARTERS.ja.md#親のワークスペース内で試す)も確認できます。

## 問題の解決

Rust、Go、C、Python の確認対象は実行中のホストです。Linux x64 と ARM64、macOS 13 以降の ARM64、Windows x64 に対応します。別の環境用に用意するには `tools/new.py` に `--target` を指定し、対象環境でテストします。

- **ライブラリが古い、または見つからない場合**　`dist/<target>` を優先し、ホスト用のコアライブラリが必要な形式で存在しないときだけ `zig-out` を探します。同じ SDK のコアと画像用の両方をそろえます。Rust、Go、C は静的ライブラリと対応するヘッダー、C はさらに `tidal_app.h` が必要です。Windows の静的ライブラリは `tidal_static.lib` 1 本で両 API を提供します。Python は同じ対象環境の共有ライブラリを使います。Windows の DLL 用インポートライブラリは静的ライブラリの代わりには使えません。
- **手元で再ビルドする場合**　Rust、Go、C には `zig build native-static -Doptimize=ReleaseSafe`、Python には `zig build native pixels -Doptimize=ReleaseSafe` を使います。`tools/doctor.py` と `tools/new.py` に `--prefix zig-out` を渡すと、`dist/` を変更せずにビルド結果を使えます。 優先される配布版が古い場合、両コマンドはローカル版のファイルを検査してから切り替えを案内します。有効なビルドを指定するまで作成先は変更しません。
- **Rust の参照先が異なる場合**　絶対パスの `TIDAL_LIB_DIR` は生成したアプリのライブラリより優先されます。`unset TIDAL_LIB_DIR`、PowerShell では `Remove-Item Env:TIDAL_LIB_DIR` で解除します。古い `CARGO_BUILD_TARGET` も解除します。
- **Go のターゲットが違う場合**　`go env GOOS GOARCH CGO_ENABLED CC` で確認します。クロスビルドの設定を解除し、cgo を有効にして C コンパイラの対象を確認します。
- **Python バインディングのバージョンが違う場合**　`build.zig.zon` と同じ SDK から `bindings/python/tidal.py` を復元します。標準の `ctypes` が使える 64 ビット版 Python で環境確認とアプリの実行を行ってください。
- **WebAssembly が無効な場合**　同じパッケージから `bindings/js/tidal.wasm` と `bindings/js/pixel.wasm` の両方を復元します。Node はパッケージのコードを読み込んだりモジュールを実行したりせずに、構造、メモリ、主要なエクスポートを確認します。別コマンドの `tidal doctor` はインストール済みのパッケージで描画テストを実行します。

Zig、C、JS、TS のアプリをコミットするときは、生成された `.gitignore` も残してください。親リポジトリで `vendor/`、`lib/`、`*.bin`、`*.a`、`*.wasm` を除外していても、同梱の SDK ファイルを Git で管理できます。

環境確認では SDK ファイルとインストール済みのツールを調べます。依存関係のインストール、プロジェクト作成、アプリのビルド、ネイティブライブラリの読み込み、端末の起動は行いません。PATH 上のツール管理ソフトやラッパーはそれぞれの設定で動作します。実際の動作は表示されたコマンドで確認します。配布物については[リリース検証](COMPATIBILITY.md)を参照してください。
