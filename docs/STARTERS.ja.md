# オフラインでアプリのひな形を作る

[English](STARTERS.md)

[C または Python](#c-または-python-で始める)、[Rust または Go](#rust-または-go-で始める) を選ぶか、以下の Zig の例から始めます。[開発環境の確認](DOCTOR.ja.md)には JavaScript と TypeScript のひな形もあります。

## Zig でプロジェクトを確認するアプリを作る

Zig 0.14.1 を用意し、ソースツリーまたは展開した Zig SDK のルートから始めます。生成も実行もオフラインで行えます。

```sh
zig build new -- my-app --template projects
cd my-app
zig build run
```

`invoice` と入力して **Invoice export** を探します。Enter で確認画面を開き、もう一度 Enter を押して完了にすると、進捗バーがいっぱいになり、操作が **Reopen** に変わります。Esc で検索を解除して矢印キーで選択を移動します。Ctrl+Q で終了します。変更は終了までメモリ上に保持されます。

選択した項目の担当者、進捗率、次の作業、過去 1 週間の編集回数が表示されます。60 列未満では詳細が一覧の下に移り、さらに狭くなると次の作業を優先してグラフを隠します。キーボードから引き続き操作できます。

[Projects](../examples/projects.zig) の 84 × 20 セルでの[操作例](tour.svg)と[静止画](projects.svg)を確認できます。

CI など端末を使わない場合は、アプリのディレクトリで `zig build test install` を実行します。画面テストが走り、実行ファイルが `zig-out/bin/projects`（Windows では `projects.exe`）に入ります。

## 最初の変更を試す

生成された `README.md` に操作方法、ビルド手順、同梱 SDK へのリンクがあります。`main.zig` はテストを含む [Projects の例](../examples/projects.zig)のコピーです。`vendor/tidal` を変更せずに試せます。

1. `projects` 配列で **Invoice export** の `.percent` を `50` から `75` に変えます。
2. `zig build test` を実行します。`invoice` を検索するテストはまだ `In progress  50%` を期待しているので失敗します。
3. 該当する 2 か所を `In progress  75%` に直してもう一度テストします。幅の広い画面と狭い画面を端末なしで確認できます。

自分のデータを使うには `Project` の各フィールドから始めます。選択リストが名前を参照するので、名前とリストの作業領域は実行中ずっと保持します。絞り込んだ後も `self.search.selected()` は元の配列の添字を返します。確定時に `Projects.event` でその添字を使います。表示処理はリサイズ時にも呼ばれる `Projects.draw` にまとめます。データの順序、名前、件数に依存するテストも合わせて更新してください。

`zig build run -- --snapshot 60 17` で文字列、`zig build run -- --svg 84 20 > preview.svg` で静止画を出力できます。どちらも対話用に端末を切り替えません。

## ひな形を選ぶ

SDK のルートから実行します。

| コマンド | 結果 |
| --- | --- |
| `zig build projects` | 作成前に一覧を試す |
| `zig build new -- --template projects "Review Queue"` | 空白のあるディレクトリ名で作成する |
| `zig build new -- my-counter` | 画面テスト付きの[カウンター](../starter/main.zig) |
| `zig build new -- queue --template jobs` | [10 万件のジョブ選択](JOBS.md) |
| `zig build new -- notes --template compose` | [複数行のエディタ](TEXTAREA.md) |
| `zig build new -- --help` | ひな形と使い方を表示する |

既定のカウンターは `--template counter` でも選べます。Enter または左クリックで加算し、Esc で終了します。実行ファイル名は `counter` です。4 種類とも実行ファイル名はひな形の名前です。変える場合は生成された `build.zig` の `app_name` を編集します。

既存の親ディレクトリの下に新しい名前を指定します。空でも既存のディレクトリは使えません。ハイフンで始まる名前には `./` を付けます。書き込みに失敗するとディレクトリが一部残ることがあります。

## 複数行の入力から始める

`zig build new -- notes --template compose` で生成し、`notes` に移動します。CI では `zig build run -- --snapshot`、端末では `zig build run` で試します。Enter で改行、Ctrl+S で標準出力に送信、Esc で取り消しです。フォームに組み込む場合は [TextArea](TEXTAREA.md) を参照してください。

## 移動と更新

`vendor/tidal` を含むディレクトリ全体を一緒に移します。マニフェストは相対パスを使い、[ビルド設定](../starter/build.zig)はアプリとテストの両方にローカルの `tidal` モジュールを読み込みます。ソースとライセンスも一緒に管理します。更新するには、`vendor/tidal` をルートに `build.zig` がある互換 SDK に置き換え、`zig build test install` を再実行します。編集した `main.zig` は別に残ります。

## C または Python で始める

フル SDK のルートで Python 3.9 以降を使い、アプリごとに新しいディレクトリを作ります。Linux と macOS では以下のコマンドで最小の例を端末なしで試せます。ソースツリーから使うときは、[環境確認](DOCTOR.ja.md)で表示された Zig のビルドを先に実行します。

```sh
python3 tools/doctor.py c python --template counter
python3 tools/new.py c my-c-app
(cd my-c-app && cc -std=c11 -Wall -Wextra -Isdk/include counter.c sdk/lib/libtidal_static.a -o counter && ./counter --snapshot)
```

```sh
python3 tools/new.py python my-python-app
(cd my-python-app && python3 -m unittest test_counter && python3 counter.py --snapshot)
```

アプリのディレクトリで `./counter` または `python3 counter.py` を実行します。Enter または左クリックで加算し、Esc で終了します。`counter.c` または `counter.py` を編集し、移動時には同梱の `sdk/` または `tidal/` を一緒に移します。生成された README に対象環境の手順があります。Windows x64 では Visual Studio の x64 開発者コマンドプロンプトで `python tools/doctor.py c python` を実行できます。

複数の部品を使う例は、`--template queue` の [C の印刷キュー](C.ja.md) と `--template snippets` の [Python の下書きエディタ](PYTHON.md) です。依存ファイルだけを用意するには、ひな形の代わりに `--library` を使います。別の環境向けに準備するには、`dist/` に対応するファイルを用意し、`--target` に `linux-x64`、`linux-arm64`、`macos-arm64`、`windows-x64` のいずれかを指定します。ビルドとテストは対象環境で行います。

## Rust または Go で始める

フル SDK ZIP を展開し、Python 3.9 以降で SDK のルートから実行します。Linux または macOS では次のいずれかを試します。

```sh
python3 tools/doctor.py rust --template projects
python3 tools/new.py rust rust-queue --template projects
(cd rust-queue && cargo test --offline && cargo run --offline -- --snapshot)
```

```sh
export CGO_ENABLED=1
python3 tools/doctor.py go --template projects
python3 tools/new.py go go-queue --template projects
(cd go-queue && go test ./... && go run . --snapshot)
```

Windows x64 では Rust MSVC または cgo を使う Go の [PowerShell 手順](INSTALL-NATIVE.md#generate-a-movable-app)に従います。ソースツリーで静的ライブラリのビルドが必要な場合、[環境確認](DOCTOR.ja.md)で Zig のコマンドが表示されます。

アプリのディレクトリで `cargo run --offline` または `go run .` を実行します。`release` で検索し、Enter で選択した項目を出力します。確認画面を先に開くには **Review** をクリックするか、Tab、Enter の順に押します。Esc で閉じると元の部品にフォーカスが戻ります。

`src/main.rs` または `main.go` を編集します。同梱の `sdk/` には対象環境用のコアと画像用ライブラリがあります。アプリと一緒に保存してください。既存のプロジェクトには[単独パッケージまたはライブラリ生成機能](INSTALL-NATIVE.md#choose-a-package)を使えます。
