# アプリを作って、保存するたびに画面を確認する

[English](PROJECT-CLI.md) · [言語別のひな形](STARTERS.ja.md) · [操作のテスト](TEST-SCREEN.md)

Python 3.9 以上と、選んだ言語の開発環境が必要です。各プロジェクトには、その言語のビルドツールを使う手順も入っています。

## SDK のコマンドを PATH に追加する

フル SDK を使い続ける場所に展開し、そのルートで macOS・Linux なら `python3 tidal install-cli`、Windows なら `python tidal install-cli` を実行します。ネットワーク接続も管理者権限も不要です。ランチャーの保存先は `~/.local/bin`、Windows では `%LOCALAPPDATA%\TidalKit\bin` です。別の場所に置くには `--bin-dir DIR` を指定します。

PATH の設定例が表示されたら、シェル（Windows では PowerShell）に貼り付けて実行します。次回以降も使うにはシェルの設定ファイルか Windows のユーザー環境変数 PATH に同じディレクトリを追加します。`tidal --version` で **Tidal Kit SDK** とインストールしたバージョンが表示されることを確認します。npm 版が起動する場合は PATH の順序を変え、SDK のランチャーを先にします。

書き込み可能な作業ディレクトリで[言語とテンプレートを選び](NEW-PROJECT.md)、アプリを試します。

```sh
tidal new my-app
cd my-app
tidal test
tidal inspect
tidal dev
```

Ctrl+C でプレビューを終了します。`tidal build` は実行用ディレクトリを、`tidal package` は ZIP とチェックサムを作成します。既定の出力先はどちらも `my-app/dist` です。対象 OS と出力方法は[配布手順](DISTRIBUTION.ja.md)を参照してください。既存のアプリには `tidal vendor 言語 プロジェクト` で追加できます。

ランチャーは展開した SDK を参照します。SDK は読み取り専用でも使えます。アンインストールするときは、作成された `tidal` リンクまたはスクリプト（Windows では `tidal.cmd` と `tidal-launch.py`）を削除します。SDK の移動や更新時は、古いランチャーを削除してから新しい SDK で `install-cli` を実行します。既存のコマンドは上書きされません。

## SDK から直接実行する

以下の例は、書き込み可能な SDK またはソース版のルートで `./tidal` を使います。ZIP の展開時に実行権限が失われた場合は `python3 tidal`、Windows では `python tidal` に読み替えてください。ランチャーをインストールした場合は作業ディレクトリから `tidal` で実行できます。

## 最初の変更を試す

Node.js 20 以上と npm が使える環境で、ファイルビューアを作ります。同梱の Wasm パッケージを使うため、レジストリへの接続は不要です。

```sh
./tidal doctor js
./tidal new js viewer
./tidal test viewer
./tidal inspect viewer
./tidal run viewer -- README.md
```

ビューアに `selection.test.js` を追加して `./tidal test viewer` を実行してみてください。データの読み取りを検査した後、Node.js がテストを自動検出します。Python のテンプレートでは `unittest discover` が新しい `test_selection.py` も検出します。JS や TS のプロジェクトを移動したら、プロジェクト内の依存関係を確認してください。手元に SDK がない場合は、親ディレクトリに別の SDK があってもテストを中止します。

`run` はアプリのディレクトリへ移動してから起動します。上の例で開くのは **viewer の README** です。**End** で末尾に移動し、**q** で終了します。ほかの場所のファイルを読むときは、`--` の後ろに絶対パスを指定できます。

次に `./tidal dev viewer` を起動します。`viewer/main.js` の `createViewer(stat.size,` を探し、`name: basename(path)` を `name: "Contents"` に変更して保存してください。プレビューはソース自体を開くので、ファイル名とバイト数の両方が変わります。構文を間違えた場合も、修正して保存すれば表示が戻ります。**Ctrl+C** で監視を終了します。

`dev` は保存後に新しいプロセスで画面を描き直します。選択位置や入力、取り消し履歴は初期状態に戻ります。アプリ内のソースと一般的なデータファイルを監視し、隠しディレクトリや依存パッケージ、ビルド出力は除外します。標準出力をファイルに向けると、更新ごとの画面を順に記録できます。パイプの読み手が終了した場合は、次の書き込みに失敗した時点で監視を終了します。端末で直接操作するには `run`、特定の操作を繰り返し再現するには[テスト用の画面](TEST-SCREEN.md)を使います。

## 分割した端末で見切れを確認する

同じアプリを 2 通りの幅で描きます。スクロールの動作は対話画面で **End** を押すと確認できます。

```sh
./tidal inspect viewer --size 36 8
./tidal inspect viewer --size 96 24
./tidal dev viewer --fit
```

`--fit` は端末のサイズに追従し、最下行に寸法や終了キーを表示します。高さが 1 行のときはプレビューだけを表示します。サイズだけが変わった場合はビルド済みのアプリを再利用します。別の環境でも同じ配置を調べるには `inspect`、`bench`、`dev` に `--size 列数 行数` を指定します。プレビューの指定範囲は全ひな形で 1〜256 列、1〜128 行です。操作に必要な広さを下回ると、アプリによっては拡大の案内や空白だけが表示されます。

## 作りたいものを選ぶ

作成先には実在する親ディレクトリの下にある未使用の名前を指定します。別の場所からは `tidal` の絶対パスも使えます。作成したプロジェクトの中では `test`、`inspect`、`dev`、`run`、`bench` のディレクトリ指定を省略できます。いずれもプロジェクトのコードを実行するので、信頼できるアプリで使ってください。

| 言語 | 作成コマンド | 編集するファイル |
| --- | --- | --- |
| Zig | `./tidal new zig desk` | `desk/main.zig` |
| Rust | `./tidal new rust inbox --template jobs` | `inbox/src/main.rs` |
| Go | `./tidal new go draft --template compose` | `draft/main.go` |
| C | `./tidal new c print-jobs --template queue` | `print-jobs/queue.c` |
| Python | `./tidal new python notes --template snippets` | `notes/snippets.py` |
| JavaScript | `./tidal new js history --template session` | `history/main.js` |
| TypeScript | `./tidal new ts colors` | `colors/main.mts` |

`./tidal list` は各言語の既定のひな形に * 印を付けます。ツール向けには `./tidal list --json` が使えます。`./tidal doctor go` のように言語を指定すると、その開発環境だけを確認できます。Rust、Go、Zig でカウンターを作るには `--template counter` を付けます。言語別の生成ツールや既存アプリへの組み込み方は[ひな形のガイド](STARTERS.ja.md)で説明しています。

Git から取得したソースでは、C、Rust、Go、Python は `zig-out` を参照します。PATH に Zig があれば、`new` はブランチの切り替えなどによる変更を差分ビルドで反映します。ビルド済みのライブラリを指定するには、`doctor` と `new` の両方に `--prefix /path/to/build` を渡します。ネイティブライブラリ、ヘッダー、言語バインディングの版を揃えてください。対象環境は[開発環境の確認](DOCTOR.ja.md)を参照してください。Git 管理外のフル SDK では、同梱のホスト用ライブラリがあればそれを使います。

TypeScript のひな形は、先に `./tidal doctor ts` で環境を確認してください。型情報の除去を有効にした Node.js 22.18 以降、または Node.js 20 以降と PATH にある TypeScript 5.5 以降の `tsc` が必要です。作成後はそのプロジェクト内にインストールしたコンパイラも使えます。

JS と TS では、`new` が npm のライフサイクルスクリプトとワークスペースを無効にして、同梱の依存パッケージをオフラインでインストールします。移動後に再インストールするには、アプリ内で `npm install --prefix . --workspaces=false --offline --ignore-scripts --no-audit --no-fund` を実行します。npm 版にも `tidal` という名前の [Node.js 向けコマンド](../bindings/js/README.md)があります。このページのコマンドは `./tidal` のようにパスを明記して呼び出してください。

## 手元のデータでプレビューする

`inspect`、`dev`、`bench` では、`--` の前にランチャーのオプション、後ろにアプリの引数を書きます。`--preview` または `--snapshot` と指定した寸法はランチャーが追加します。アプリに渡す相対パスの起点はプロジェクト内です。最初の例では `viewer/README.md` を開きます。

```sh
./tidal inspect viewer --size 50 8 -- README.md
./tidal inspect notes --size 64 8 -- --filter meeting --theme light
./tidal bench draft --rounds 3 -- --wrap=prose
```

アプリの外にあるファイルも `./tidal dev viewer -- ../data/rows.csv` で監視できます。パスは独立した引数にします。起動後の作成や置き換えにも追従し、描画中にファイルや端末サイズが変わった場合は古い画面を破棄します。アプリのヘルプを読むときは `./tidal run APP -- --help` を使います。ヘルプを描画結果として計測しないよう、プレビューでは `-h` と `--help` を受け付けません。

標準入力を読むアプリには `--stdin-file` で通常のファイルを指定します。この相対パスの起点はランチャーを実行したディレクトリです。次の例では Jobs にタブ区切りのデータを 1 行渡します。

```sh
./tidal new go queue --template jobs
printf '99\tCargo sample\tqueued\n' > jobs.tsv
./tidal inspect queue --stdin-file jobs.tsv -- --tsv
./tidal dev queue --stdin-file jobs.tsv -- --tsv
```

計測時も含め、プレビューのたびにファイルを先頭から読み直します。`dev` はアプリの外にある入力ファイルの変更も監視します。出力先やログには別のファイルを使ってください。`--stdin-file` を省略すると標準入力は空になります。キーやマウスの操作を再現するには[テスト用の画面](TEST-SCREEN.md)を使います。

## 画面の変化を CI で見つける

```sh
./tidal inspect viewer > expected.txt
./tidal inspect viewer --check expected.txt
./tidal inspect viewer --json
./tidal bench viewer --rounds 20
```

- 最初の出力を一度だけ保存し、内容を確認してバージョン管理します。CI では比較だけを実行します。違いがあれば標準エラーに差分を表示し、終了コード 1 を返します。行末の空白も比較対象です。出力は UTF-8、改行は LF で、最終行にも改行が付きます。比較用ファイルには CRLF も使えます。
- JSON には言語、ソースファイル名、指定サイズ、画面本文と本文の SHA-256 が入ります。`size` が null なら、そのひな形の既定サイズです。色やセル属性を調べるには[スナップショット API](SNAPSHOTS.md)を使います。
- `bench` はビルドと予備実行を 1 回ずつ行い、その後の実行時間の中央値と p95 をミリ秒で返します。プロセス起動、ランタイムの読み込み、画面出力と読み取り、終了とテキストの検査を含みます。古い Node.js では TypeScript のコンパイルも毎回含まれることがあります。表示が変われば計測を中止します。描画や実端末への初回出力を個別に測る方法は[性能ガイド](PERFORMANCE.md)にあります。

プロジェクトの種類は生成時のソース名と SDK の配置から判定します。エントリーファイルの改名、依存関係の切り替え、複数の実行ファイルの追加後は各言語のビルドツールを直接使ってください。[結合テスト](../tests/project_commands.py)では生成、移動、テスト、画面比較と計測を実行します。
