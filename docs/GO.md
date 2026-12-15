# Go で Tidal Kit 2.0.0 を使う

Go 1.20 以上の cgo で、同梱の Tidal Kit C ABI を直接呼び出します。Go 側の依存は標準ライブラリだけです。対象は Linux、macOS、[Windows x64 プレビュー](#windows-x64-プレビュー) です。対象環境用の C コンパイラと、Go パッケージと同じビルドのヘッダーとネイティブライブラリが必要です。Wasm と `CGO_ENABLED=0` のビルドには対応していません。

[GitHub の v2.0.0 リリース](https://github.com/Aero123421/tidal-kit/releases/tag/v2.0.0)のフル SDK ZIP には Linux x86-64、Linux ARM64、macOS 13 以降の ARM64、Windows x64 用の静的・共有ライブラリがあります。主な対象は Linux x86-64 です。Linux ARM64（[QEMU で一部を確認](ARM64.md)）、macOS ARM64、Windows x64 はプレビュー版です。Go 単体の配布パッケージとフル SDK では Zig のインストールは不要です。SDK を切り替えるときは `CGO_CFLAGS` と `CGO_LDFLAGS` から旧版へのパスを外してください。`-L` が旧版を指していると、生成したアプリでも同梱のライブラリより旧版が優先されます。

ソースから静的ライブラリを作る場合は、ルートで Zig 0.14.1 を使って `zig build native-static -Doptimize=ReleaseSafe` を実行します。

このチェックアウトでは、[画面幅に合わせて詳細や操作名を表示する例](#画面が狭くても再試行と終了を残す)も試せます。これは v2.0.0 より後に追加した機能です。

## 新しいアプリを作る

Python 3.9 以上を使い、SDK のルートで実行します。作成先にはまだ存在しないディレクトリを指定します。ソースからビルドした場合は、配布版の `dist/` を参照しないように次の Python コマンド両方に `--prefix zig-out` を追加してください。

```sh
export CGO_ENABLED=1
python3 tools/doctor.py go --template jobs
python3 tools/new.py go go-jobs --template jobs
cd go-jobs
GOWORK=off go test ./...
GOWORK=off go run . --snapshot
```

生成したアプリは常に Tidal を静的リンクするため、ビルドタグは不要です。対話操作を試すには `GOWORK=off go run .` を実行します。`main.go` と `main_test.go` を編集し、対象環境のライブラリを含む `sdk/` も一緒に保存してください。生成後はフル SDK から切り離してビルドできます。親に `go.work` があっても、アプリ単位で依存をまとめるには生成先で `GOWORK=off go mod vendor` と `GOWORK=off go test -mod=vendor ./...` を実行します。ワークスペース全体で一つの `vendor/` を使う場合は、Go 1.22 以降でアプリを `go.work` に追加し、親のルートで `go work vendor` を実行します。その場合はテストでもワークスペースを有効にします。`sdk/bindings/go/` 内のヘッダーと静的ライブラリもモジュールと一緒にコピーされます。

`go build .` が `error obtaining VCS status` で止まったら、作成先で `git status` が動くか確認してください。親の Git 情報を読み取れない展開先では、リビジョン情報を省いて `go build -buildvcs=false .` でローカルビルドできます。

| テンプレート | 操作 |
| --- | --- |
| [counter](../bindings/go/cmd/counter/main.go)（既定） | Enter またはクリックで加算し、Esc で終了します。 |
| [projects](../bindings/go/cmd/projects/main.go) | 検索結果を選んで Enter で出力します。Tab で Review に移動すると、出力前に選択内容を確認できます。 |
| [jobs](../bindings/go/cmd/jobs/main.go) | 10 万件のうち表示中の行だけを描きます。`--tsv` でヘッダーのない ID・名前・状態の 3 列を標準入力から読み、Enter で ID を出力します。 |
| [compose](../bindings/go/cmd/compose/main.go) | Enter で改行、Ctrl+S で標準出力へ。`--wrap=word` または `--wrap=glyph` で[折り返し](TEXTAREA.md#grow-a-draft-as-you-type)を試せます。 |

4 種類とも `--snapshot` で端末を開かずに表示を確認できます。Jobs と Compose は制御端末を使うので、対話中でも標準出力をファイルに保存できます。Projects も標準入力か標準出力が端末でない場合は制御端末を使います。

## Windows x64 プレビュー

Go 1.24.4 と Zig 0.14.1 の C コンパイラで Windows x64 向けにクロスビルドし、Wine 上で端末を使わない描画テストを実行しました。独立した Win32 コンソールでは Compose、Jobs、Projects、Choose、Worker の操作と終了時の復元を確認しました。[Windows Server 2025 の CI](https://github.com/Aero123421/tidal-kit/actions/runs/49320317437/job/151761530516) では静的・共有の両方でテストし、依存先を同梱したひな形をオフラインでビルドしました。

64 ビット版の Go を使い、フル SDK のルートから PowerShell で実行します。**ソースから試す場合だけ**、次の 2 行を先に実行します。Windows では指定しない限り `dist/windows-x64/lib` が `zig-out/lib` よりも優先されます。

```powershell
zig build native pixels native-static -Doptimize=ReleaseSafe
$env:CGO_LDFLAGS = '"-L' + (Resolve-Path ./zig-out/lib).Path + '"'
```

次の手順は共通です。同じ場所でライブラリを入れ替えた場合は Go コマンドに `-a` を追加し、再ビルドしてください。

```powershell
$env:CGO_ENABLED = '1'
$env:CC = 'zig cc -target x86_64-windows-gnu'
Set-Location bindings/go
go test -tags 'tidal_static,tidal_pixels' ./...
go run -tags tidal_static ./cmd/projects --snapshot
go run -tags 'tidal_static,tidal_pixels' ./cmd/pixels --png tide.png
```

Windows の静的リンクでは `tidal_static.lib` 1 本を使います。`tidal_pixels` タグが有効な場合は同じファイルから画像用のオブジェクトも取り込めます。[共有リンクの手順](../bindings/go/README.md#windows-x64-preview)では `tidal_static` タグを外し、対応する DLL を実行ファイルと同じ場所に置きます。

生成したプロジェクトで同梱のライブラリを使うには、上で変更した `CGO_LDFLAGS` を元に戻します。同じコンパイラ設定で SDK のルートから `python tools/new.py go go-projects --template projects` を実行してください。ローカルビルドを使う場合は `--prefix zig-out` を追加します。`go-projects` に移動して `go test ./...` と `go run . --snapshot` を試せます。

既定では標準入出力をコンソールにつなぎます。`TerminalOptions{ControllingTTY: true}` を指定すると、接続済みのコンソールの `CONIN$` と `CONOUT$` を開くため、標準入出力にパイプを使えます。コンソールに接続していないプロセスでは失敗します。

[Worker](../bindings/go/cmd/worker/main.go) は標準入力にリダイレクトした通常ファイルの SHA-256 を計算します。PowerShell からは `bindings/go` で `go build -tags tidal_static -o worker.exe ./cmd/worker` の後に `cmd.exe /d /c ".\worker.exe < go.mod"` を実行し、Enter を押します。

Windows の対話モードでは `InlineRows` を 0 にしてください。正の行数を指定すると `Run`、`RunContext`、`PickWithOptions` は `ErrTerminalUnsupported` を返します。`NewTestScreen` は Windows でもインライン表示を再現できます。

## フル SDK のサンプルを試す

フル SDK の `bindings/go` を直接使う場合は共有リンクが既定です。静的リンクには `-tags tidal_static` を付けます。SDK のルートから実行します。

```sh
cd bindings/go
CGO_ENABLED=1 go run -tags tidal_static ./cmd/projects
CGO_ENABLED=1 go test -tags tidal_static ./...
```

[Projects](../bindings/go/cmd/projects/main.go) は `NewPicker` と `Markdown`、`Columns` と `Rows` を組み合わせます。`HighContrastDark()` と `HighContrastLight()` も選べます。端末なしで試すには `./cmd/projects` の後に `--snapshot` を付けます。

[Projects の操作例](../bindings/go/cmd/projects/main.go)では、Tab を押してから Enter を押すか、Review をクリックすると確認画面が開きます。Tab と Shift+Tab で Print と Cancel を切り替えます。Esc で閉じると、表示できる場合は Review にフォーカスが戻ります。画面を縮めて Review が隠れた場合は Enter を押しても確定しません。画面を広げるか、Tab で検索欄に移動してください。

[Split](../bindings/go/split.go) を使うと、2 つの領域の境界をキーやマウスで動かせます。モデルに `ui.Split` を値として保持し、描画のたびに `p, err := split.Layout(s.Area(), ui.SplitOptions{MinFirst: 8, MinSecond: 12, KeepSecond: true})` を呼びます。エラーを確認し、`p.First`、`p.Divider`、`p.Second` を描画します。この例では幅が 21 列未満になると後者だけを表示し、広げると以前の比率に戻ります。[キー操作とドラッグの例](GO-COMPONENTS.md#resize-panes-with-a-divider)も参照してください。

[FocusRouter](../bindings/go/focus.go) は複数の部品に入力を振り分けます。`ui.NewFocusRouter(2)` で作成し、エラーを確認してから `defer router.Close()` で解放します。各部品に 0 以外の固定 ID を割り当てます。描画のたびに `router.Sync(s, regions, modal)` で位置を更新し、返された ID の部品にフォーカスを表示します。確認画面では `modal` を true にして、その中の部品に `Modal: true` を指定します。

確認画面の開閉や書類の入れ替えで操作対象が変わったら `router.Invalidate()` のエラーを確認し、再描画を要求します。次の `Sync` まで `Handle` は宛先を返さず入力を消費します。戻る先の ID を保持し、押下や貼り付けは取り消します。ルーター外で扱うショートカットは別に制御してください。

`r, err := router.Handle(e)` のエラーを確認し、`r.Target` が 0 以外なら元のイベントをその部品に渡します。`r.Consumed` が true でもこの処理は必要です。その場合はアプリ全体のショートカットを実行しません。

Projects では各ボタンに `Capture: true` を指定し、`Handle` の直後に `id, err := router.Confirmed()` を呼びます。エラーを確認してから、目的のボタンの ID と比較します。マウスの左ボタンを押したときと同じボタンの上で離すと確定します。外側で離せば取り消せます。

描画時は `Sync` の後で `held, err := router.Pressed()` を呼び、エラーを確認します。`held` が描画するボタンの ID と一致したら、`s.ButtonState` に `ui.ButtonPressed` を渡してラベルに下線を付けます。修飾キーなしの Enter とスペースはキャプチャなしでも確定します。押した瞬間に実行する場合は `r.Activated` を使います。[詳細とテスト方法](GO-COMPONENTS.md#route-input-between-controls)も参照してください。

[別モジュールから利用](INSTALL-NATIVE.md) · [画面部品の API](GO-COMPONENTS.md) · [NewTestScreen で時刻・入力・表示を検査](TEST-SCREEN.md)

## 既存アプリに追加する

アプリの `go.mod` があるディレクトリで、[配布形式](INSTALL-NATIVE.md#choose-a-package)に応じて次のいずれかの方法で `third_party/tidal` を新規に作成します。

**Go 単体のパッケージを使う場合**は Python もフル SDK も不要です。Linux x86-64 では、アーカイブと信頼できるチェックサムのファイルを `go.mod` と同じ場所に置きます。

```sh
file=tidal-kit-go-2.0.0-linux-x64.tar.gz
sha256sum -c "$file.sha256" &&
  mkdir -p third_party &&
  mkdir third_party/tidal &&
  tar -xzf "$file" --strip-components=1 -C third_party/tidal
```

Linux ARM64 と macOS ARM64 では、ファイル名の `linux-x64` をそれぞれ `linux-arm64` と `macos-arm64` に置き換えます。macOS での検証には `shasum -a 256 -c "$file.sha256"` を使います。

**フル SDK から生成する場合**は、アプリと同じ親ディレクトリに `tidal-kit` を置き、Python 3.9 以上で実行します。ローカルビルドを使う場合は、次の Python コマンドに `--prefix ../tidal-kit/zig-out` を追加してください。

```sh
mkdir -p third_party
python3 ../tidal-kit/tools/new.py go third_party/tidal --library
```

どちらの場合もアプリの `go.mod` に次の 2 行を追加します。

```go
require github.com/Aero123421/tidal-kit/bindings/go/v2 v2.0.0
replace github.com/Aero123421/tidal-kit/bindings/go/v2 => ./third_party/tidal
```

import にも `/v2` を付けます。次節の例を新規モジュールに置く場合は `go run .` で起動できます。単体パッケージと `--library` で生成したモジュールは常に静的リンクです。`go test ./...` と `go build ./...` をそのまま使えます。`-tags tidal_static` を付けても動作します。

`link.go` には静的ライブラリのダイジェストが含まれます。`tidal.h` を含むパッケージ全体を一緒に更新してください。vendor を使う場合は import の追加後と更新のたびに `go mod vendor` を実行します。これらのファイルもコピーされます。バイナリの配布時は `LICENSE` と `NOTICE` を添付してください。

フル SDK を直接参照する場合は `replace` の右辺を `../tidal-kit/bindings/go` に変更します。この構成では静的リンクに `-tags tidal_static` が必要です。Go パッケージだけをコピーした場合や vendor を使う場合は [cgo にヘッダーとライブラリのパスを指定](INSTALL-NATIVE.md#go-vendoring-with-a-sibling-sdk)します。

## 候補を選ぶ

次の例を別モジュールの `main.go` に置きます。入力で絞り込み、上下キーで移動し、Enter で確定します。

```go
package main

import (
    "fmt"
    "log"
    "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func main() {
    labels := []string{"開発", "検証", "本番"}
    i, ok, err := tidal.PickCLI(labels, tidal.TerminalOptions{ControllingTTY: !tidal.StandardTTY()})
    if err != nil {
        log.Fatal(err)
    }
    if ok {
        if _, err := fmt.Println(labels[i]); err != nil {
            log.Fatal(err)
        }
    }
}
```

`ok` が真なら `i` は元のスライスの 0 始まりの位置です。Esc、Ctrl+C、入力終了では `ok=false`、`err=nil` です。1〜16,384 件、各項目の区切り 1 バイトを含めて合計 1 MiB までの UTF-8 を渡します。項目内の NUL は使えません。`PickCLI`、`Pick`、`PickWithOptions`、`PickContext` の検索語は 4,096 バイトまでで、貼り付け時は末尾の改行を 1 つ取り除きます。画面に埋め込む `NewPicker` は検索語が 1,024 バイトまでで、改行を含む貼り付けを拒否します。

単独のコマンドでは [choose](../bindings/go/cmd/choose/main.go) のように、単一選択には `PickCLI`、複数選択には `PickManyCLI` を使います。どちらも選択結果をパイプに書き出す前にシグナルの通知を解除します。

呼び出し元で終了やタイムアウトを管理する場合は、`tidal.PickContext(ctx, labels, term)` や `tidal.PickManyContext(ctx, labels, term)` にコンテキストを渡します。単一選択ではコンテキストをキャンセルすると `ok=false` と `ctx.Err()` に一致するエラーが返ります。Linux と macOS では端末への出力が滞っているときもキャンセルできます。端末の復元にも失敗した場合は `errors.Is(err, tidal.ErrTerminalIO)` も真になります。

### 検索で隠れたチェックを見直す

このチェックアウトの Go パッケージ、ヘッダー、ライブラリを組み合わせてください。配布版 v2.0.0 では使えません。`choose --multi` で Tab を押して 1 件選び、別の項目を検索してから F3 を押すと、検索で隠れたチェックも入力順に並びます。F2 で外したチェックは同じ行で F2 を押すと戻せます。全件を外すと Enter は確定しません。

埋め込む場合は `NewMultiPicker` で作った `p` に対し、初期化時に `if err := p.SetReviewEnabled(true); err != nil { return err }` を実行します。`open, err := p.Reviewing()` で見直し中なら、アプリの終了処理より先に Esc を `p.Handle(event)` へ渡してください。Esc または F3 で変更を保ったまま元の検索に戻ります。`PickChanged` で再描画するまで、切り替え直後の Enter とクリックは無効です。`Count()` は見直しを開いた時点の行数を返します。出力件数には `Checked()` で得たスライスの長さを使います。

## 対話アプリを書く

[カウンター](../bindings/go/cmd/counter/main.go) のように `tidal.App` を実装し、`tidal.RunCLI(&model, tidal.Options{})` を呼びます。`RunCLI` は実行中だけ割り込み、SIGTERM、SIGHUP の通知を受け取り、対応する環境でコンテキストをキャンセルします。呼び出し元ですでにシグナルを処理している場合は、そのコンテキストを `RunContext` に渡します。

- `Event(tidal.Event) tidal.Action` で状態を更新して `tidal.Ignore`、`tidal.Redraw`、`tidal.Quit` を返します。クリックも使う場合は `tidal.Options{Mouse: true}` を渡します。
- `Draw(*tidal.Surface) error` では `Size()` に合わせて 1 画面を描きます。`Resize`、`Present`、`Close` はランタイムが担当します。テストでは `tidal.New(40, 8)` の画面を `Draw` に渡し、`Snapshot()` で確認できます。
- `tidal.Options{TickInterval: 100 * time.Millisecond}` を使う場合は `Tick() tidal.Action` を実装します。初回描画の直前と、フォーカス中の指定間隔ごとに呼ばれます。遅れた回はまとめて 1 回です。0 で無効、正の値はミリ秒単位で切り上げ、上限は `math.MaxUint32` ミリ秒です。

既定の `Run` と `Pick` は対話端末の標準入出力を占有します。パイプには [choose](../bindings/go/cmd/choose/main.go) のように `PickCLI` と `TerminalOptions{ControllingTTY: true}` を使います。Linux と macOS では `InlineRows: 6` を追加して 6 行に収め、Windows では全画面で表示します。インライン表示でマウスは使えません。非空の `NO_COLOR` で単色になります。通常終了・エラー・同じ goroutine の panic で端末の復元を試みます。`Run`、`RunContext`、`Pick` はシグナルハンドラーを変更しません。`os.Exit` や `log.Fatal` は defer を実行しないため、コールバック内ではエラーを返し、`Run` の後に終了処理をしてください。

既定では Ctrl+C は `Event` に届く前にアプリを終了します。アプリ側で処理する場合は [QuitOnCtrlC() bool](../bindings/go/README.md#handle-ctrlc-in-your-app) を実装して `false` を返し、Esc など別の終了キーを用意します。`Run`、`RunCLI`、`RunContext`、`NewTestScreen` は開始時に 1 回だけ設定を読みます。通常の貼り付けに含まれるバイト値 3 は `PasteByte` で届きます。

`RunCLI`、`PickCLI`、`PickManyCLI` では、貼り付けが途中で止まったとき、入力が途絶えてから 500 ミリ秒以上待って Ctrl+C だけを押すと、選択を確定せずに終了できます。`QuitOnCtrlC` が `false` の場合も有効です。この 3 関数には `TIDAL_INTERRUPT_PASTE` に対応する同じ SDK のネイティブライブラリが必要です。

### バックグラウンド処理と画面部品

- [ポップアップの配置例](../bindings/go/README.md#anchor-a-popup) では、描画のたびに最新のボタン位置と画面範囲を絶対座標で `PlacePopup` に渡します。表示中は `FocusRouter.Sync` の最後の引数を `true` にして背後への入力を防ぎます。`Hit(x, y)` はフォーカスを変えずにポインターの下の ID を返し、対象がないときは 0 です。Esc などで閉じたら通常の領域を `false` で登録し直します。
- [表からジョブを選ぶ例](../bindings/go/README.md#select-cells-in-a-data-grid) では `DataGrid.Draw` に表示中のセルだけを渡します。Shift と矢印キーで範囲選択、見出しのクリックで並べ替え、Enter でジョブ ID を出力します。行を入れ替えたら、件数が変わらなくても `SetRows` を呼びます。
- [更新される一覧を絞り込む例](../bindings/go/README.md#filter-a-changing-list) では `tidal.NewField("", tidal.MaxQueryBytes)` で検索欄を作り、`FilterIndex.Append` で表示名を追加します。`Filter` の結果は元の行の添字です。`FieldEdited` で検索し直し、`FieldSubmitted` のときだけ選択を確定します。貼り付けが拒否された場合は、編集し直すか Esc を押すまで Enter で確定できません。
- [ファイルの SHA-256 を計算する例](../bindings/go/cmd/worker/main.go) では、ワーカーが進捗を送った後に `Options.Wake` のチャネルへ通知します。通知がまとめられることがあるため、`Wake() tidal.Action` で届いているデータをまとめて読み、画面を更新します。画面の操作は `RunContext` を呼ぶ goroutine が担当します。フォーカスがなくても通知は届きます。コンテキストのキャンセルで入力待ちを解除できます。Linux と macOS では端末への出力待ちも解除できます。出力が滞ると、入力設定を復元できてもカーソルや画面が元に戻らない場合があります。実行中のコールバック、ファイルの読み取り、Windows のコンソール出力は完了を待ちます。
- [コマンドパレットと差分表示](../bindings/go/README.md#choose-a-command-and-review-a-patch) では `CommandChosen` のときだけコマンドを実行します。`CommandDisabled` でも元の添字が返ります。`DiffView.SetSplit(true)` で左右分割を指定しても、表示幅が 72 列未満になると 1 列に戻ります。描画後の `Info()` で現在の表示方式を確認できます。
- [画面部品のガイド](GO-COMPONENTS.md) では複数行の編集、仮想リスト、TSV の入力形式も扱います。

### 選択した差分行にコメントを付ける

このチェックアウトの Go パッケージ、ヘッダー、ライブラリが必要です。配布版 v2.0.0 にはありません。左右分割でも `info, err := view.Info()` でエラーがなく `info.HasSelection` が真なら、`row, ok, err := view.Row(info.Selected)` で[選択行を取得](../bindings/go/README.md#attach-a-comment-to-a-diff-row)できます。範囲外では `ok=false`、`err=nil` です。コメントと一緒に対象パッチと 0 始まりの `row.Index` を記録すると、後で `view.SelectRow(index)` でその行に戻れます。

追加行・共通行には `row.NewLine`、削除行には `row.OldLine` を使います。行番号は 1 始まりで、見出しと注記は両方とも 0 です。`row.Path` はパッチ上の表示名です。`row.Text` とともに Go にコピーされ、`Close` 後も参照できます。どちらも NUL や制御文字を含められるので、端末へ直接出力する前にエスケープしてください。

### 表で表示中のセルだけを確定する

このチェックアウトの [ジョブ選択の例](../bindings/go/README.md#select-cells-in-a-data-grid) で、`GridActivate` の `q.chosen = q.rows[result.Row][0]` の直前に次のコードを追加します。カーソルが表示範囲を外れているときは、最初の Enter で再描画を求めます。表示された行を確認してから、もう一度 Enter で確定します。

```go
_, visible, err := q.grid.CursorBounds()
if err != nil { q.err = err; return tidal.Quit }
if !visible { return tidal.Redraw }
```

ポップアップを置くときは、第 1 戻り値をアンカーに使えます。固定列も含めて、現在のセルが占める範囲を画面上の絶対座標で返します。画面サイズが変わったら再描画してください。`CursorBounds` は最後に確定した配置を参照します。端末への出力完了は確認できません。

初回のレイアウト前は `visible` が偽でも Enter が使えます。描画済みの行を `SetRows` で差し替えた後は、キーで別のセルに移動するか再描画すると確定できます。`Draw` や `WithLayout` で配置処理が始まると、カーソルのセルが表示範囲に入った状態で処理が正常に完了するまで Enter による確定はできません。描画を中断した場合も、表を非表示にした場合も同様です。

## 描画だけを組み込む

```go
package main

import (
    "io"
    "os"

    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func draw(out io.Writer) error {
    ui, err := tidal.New(60, 8)
    if err != nil { return err }
    defer ui.Close()
    if err := ui.Clear(0x0b101b); err != nil { return err }
    style := tidal.Style{FG: 0x69e1e5, BG: 0x0b101b, Attrs: tidal.Bold}
    if _, err := ui.Text(2, 1, "サンプル", style); err != nil { return err }
    return ui.Present(out)
}

func main() {
    if err := draw(os.Stdout); err != nil { panic(err) }
}
```

[負荷と詳細を表示する例](../bindings/go/README.md#color-a-reading-and-scroll-its-details) では、`ColorScale` であらかじめ配色を作り、`Ink` で背景に対して読みやすい文字色を選びます。`Mono` では `ContrastRatio` の第 2 戻り値が `false` になり、`Ink` は最初の候補を返します。詳細の行数は表示幅に合わせて `WrappedHeight` で測り、`WrappedText` に折り返し後の開始行を 0 始まりで渡します。コードの字下げを残すには両方に `WrapGlyph` を指定します。

[ANSI 付きのログを 1 行表示する例](../bindings/go/README.md#display-a-log-line-and-inspect-cells) では、`ANSILine` で描画し、`tidal.ANSIWidth` でスクロール前の幅を測ります。リンク先や端末操作の制御列は破棄されますが、色の指定で文字を隠せます。信頼できない入力には `tidal.ANSIPlain` と読みやすい配色を指定してください。

### 長いログで検索位置に横スクロールする

このチェックアウトのバインディングと同じ版のネイティブライブラリを使います。行ごとに `NewIndexedANSILine` で一度だけ準備し、検索語が変わったときに `Find` を呼びます。次の例は 5 列 2 行の画面に、行頭の `ok  …` と検索位置の `東京…` を並べます。色の指定をまたぐ語も見つかります。

```go
func showLogMatch(s *tidal.Surface) error {
    line, err := tidal.NewIndexedANSILine("ok\t東\x1b[31m京\x1b[0mOK", 4)
    if err != nil { return err }
    defer line.Close()

    opts := tidal.IndexedANSIOptions{
        Style: tidal.Style{FG: 0xe6edf3, BG: 0x101820},
        Colors: tidal.ANSIPlain, Ellipsis: true,
    }
    if _, err := s.IndexedANSILine(0, 0, 5, line, opts); err != nil { return err }
    start, end, ok, err := line.Find("東京")
    if err != nil || !ok { return err }
    opts.Scroll = start
    opts.Highlight = &tidal.ANSIHighlight{Start: start, End: end}
    _, err = s.IndexedANSILine(0, 1, 5, line, opts)
    return err
}
```

`line.FindWithOptions("ok", tidal.ANSIFindOptions{Backward: true})` は末尾の `OK` に一致します。`CaseSensitive: true` も指定すると、先頭の小文字の `ok` に一致します。

入力は改行以降を含めて 1 MiB までです。対象は最初の LF の直前までで、`Width()` は横スクロール前の表示幅を返します。検索語は UTF-8 で 512 バイトまでです。空なら一致しません。`Find` が返す範囲は 0 始まりで、末尾を含みません。この例では `[4, 8)` です。`Scroll` を変えても同じ範囲で強調できます。`ANSIHighlight.Style` を省略すると基本の前景色と背景色を入れ替えます。行を破棄するときに `Close` を呼びます。

## 画面が狭くても再試行と終了を残す

**このチェックアウトで使える例です。** v2.0.0 の配布物には、この例のペイン分割とショートカットバーの API は含まれません。Zig 0.14.1 と Python 3.9 以上を使い、リポジトリのルートで実行します。

```sh
zig build native-static -Doptimize=ReleaseSafe
python3 tools/new.py go queue-go --prefix zig-out
cd queue-go
```

`cmd/queue` ディレクトリを作り、次のコードを `cmd/queue/main.go` に保存して `GOWORK=off go run ./cmd/queue` を実行します。対話画面を開かずに、幅の違う 2 つの表示を比較できます。

```go
package main

import (
    "fmt"
    "log"

    tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func preview(width int) error {
    s, err := tidal.New(width, 2)
    if err != nil { return err }
    defer s.Close()

    theme, err := tidal.ThemePreset(tidal.PresetHarbor)
    if err != nil { return err }
    sys := tidal.DesignSystem{Theme: &theme}
    body := tidal.Rect{Width: width, Height: 1}
    panes, err := sys.Split(body, tidal.WorkspaceOptions{})
    if err != nil { return err }
    job := tidal.WorkspaceRow{Label: "Build 42", Meta: "Failed", State: tidal.StateSelected}
    if _, err := s.WorkspaceRow(panes.List, job, sys); err != nil { return err }
    if panes.HasDetail {
        reason := tidal.WorkspaceHeading{Title: "Unit test timeout"}
        if err := s.WorkspaceHeading(panes.Detail, reason, sys); err != nil { return err }
    }

    footer := tidal.Rect{Y: 1, Width: width, Height: 1}
    keys := []tidal.Hint{
        {Key: "R", Label: "Retry", Priority: 2},
        {Key: "F1", Label: "Help"},
        {Key: "Q", Label: "Quit", Priority: 1},
    }
    bar, err := s.HintBar(footer, keys, tidal.HintBarOptions{Theme: &theme, KeepGap: true})
    if err != nil { return err }
    text, err := s.Snapshot()
    if err != nil { return err }
    fmt.Printf("%d columns, %d shortcuts\n%s\n", width, bar.Shown, text)
    return nil
}

func main() {
    for _, width := range []int{80, 23} {
        if err := preview(width); err != nil { log.Fatal(err) }
    }
}
```

80 列では、ビルド 42 が失敗した理由が右側に表示されます。23 列では詳細が消え、一覧に `Failed` が残ります。3 つの操作名とキーで 20 セルを使います。`KeepGap: true` を指定すると操作の間に最低 2 セルずつ必要になるため、優先度の低い Help が消えます。23 を 24 に変えると、一覧のまま Help が戻ります。この例では表示だけを確認し、キー入力は処理しません。

## 操作欄に収まらないキーもヘルプで確認する

上の `preview` の `return nil` の直前に次のコードを追加します。23 列では、同じ `keys` を使って F1 を含むヘルプを最後のページまで出力します。`HintGuide` は指定範囲を消去し、操作名を省略せずに定義順で表示します。

```go
if bar.Shown < len(keys) {
    opts := tidal.HintGuideOptions{System: sys}
    for {
        page, err := s.HintGuide(s.Area(), keys, opts)
        if err != nil { return err }
        text, err := s.Snapshot()
        if err != nil { return err }
        fmt.Printf("Help %d–%d/%d\n%s\n", page.First.Item+1, page.End, page.Count, text)
        if page.PageDown == page.First { break }
        opts.First = page.PageDown
    }
}
```

最終ページも 2 行を使うため、F1 が両方のページに表示されます。対話画面では 1 フレームに 1 ページを描画します。矢印キーで `opts.First` に `page.Previous` または `page.Next` を設定します。画面が一時的に隠れたときの表示位置は 0 になるため、リサイズ時は指定した位置をそのまま保持します。小さな `Canvas` に描画する前に、`tidal.MeasureHintGuide(width, 0, keys, opts)` の戻り値の `TotalRows` で必要な行数を確認できます。

## 画像とメニューを重ねる

[`ImageProtocol()` で `tidal.ImagesAuto` を返す](../bindings/go/README.md#mix-high-resolution-images-and-cell-widgets)と、対応端末で 8 枚まで高解像度の画像を表示できます。毎回 `Draw` で画像を描き、表示はアプリのループに任せます。`Snapshot()` や [`SnapshotSVG(tidal.SVGOptions{})`](SNAPSHOTS.ja.md) では転送待ちの画像をセルで記録し、端末への画像転送は保たれます。`Render()` ではそのフレームのセル表示が確定します。

画像の後にメニューを描きます。転送画像の幅と高さがそれぞれ表示領域の列数と行数で割り切れ、見える部分を 16 個以内の矩形に分けられれば、[高解像度表示](PANES.md)を維持できます。条件を満たさない部分表示にはセルを使います。メニューだけが動くときは、キャッシュした RGB タイルを再送せずに配置を更新できます。

## ベクターパスの描画と当たり判定

[`tidal_pixels` のピンの例](../bindings/go/README.md#draw-and-hit-test-a-vector-path) では、`NewVectorPath` で輪郭を一度だけ作り、複数のフレームで使い回します。生成に成功したら `defer pin.Close()` を指定します。曲線の許容誤差に 0 を渡すと 0.2 になります。

`m := tidal.Transform{}.Scale(2, 2).Translate(28, 46)` は拡大してから移動します。`FillPath` と `Contains` には同じ変換と塗りつぶし規則を渡します。`StrokePath` と `ContainsStroke` の線幅は変換後のピクセル単位です。当たり判定には画像内のピクセル座標を使います。クリップや透明度は判定に影響しません。

## 表示内容を文字列で確認する

特定のセルだけを調べるには `cell, ok, err := ui.CellAt(x, y)` を使います。`cell.Text()`、`cell.Width`、`cell.Style` で文字と幅、表示色や属性を確認できます。全角文字の後半のセルは空文字で幅は 0 です。`ui.TextCursor()` は IME 用に指定した入力位置を返します。どちらも `TestScreen` の `Step` 後に使えます。

`(*Surface).Snapshot() (string, error)` は現在のセルを UTF-8 で複製します。行末の空白を残し、行の間にだけ LF を入れます。全角文字は 1 回だけ書き出し、色、ANSI 制御列、画像オーバーレイを含みません。取得した文字列はリサイズ後も、画面を閉じた後も保持できます。

次の関数は描画中の内容を検査し、通常の差分を出力します。スナップショットは `Render()` の比較基準を変えません。長さの問い合わせからコピーまで画面をロックし、全セルを読みます。閉じた画面では `ErrClosed`、ネイティブ側の長さや UTF-8 が不正な場合は `ErrRender` を返します。

```go
func inspectAndPresent(ui *tidal.Surface, out io.Writer) (string, error) {
    grid, err := ui.Snapshot()
    if err != nil { return "", err }
    return grid, ui.Present(out)
}
```

## 取り扱い

- `New` に続けて `defer ui.Close()` を設定します。Go の値をコピーした場合も同じネイティブ状態とロックを共有します。Close 後は全コピーが閉じた状態になります。
- `Render()` は Go 所有のバイト列にコピーしてからロックを解放します。変更なしでは nil を返します。出力を破棄したら `Invalidate()` を呼びます。`Present(w)` は書き込みエラーや短い書き込みで次回の全画面描画を要求します。外側のバッファの Flush に失敗した場合は手動で Invalidate します。
- メソッド単位で直列化します。1 フレームの作成から出力までは一つの goroutine が担当してください。複数の goroutine が同時に Present を呼んだ場合、出力先の書き込み順序まで保証しません。
- `TextN` の幅は列数、`Line` の座標は 1 セルを横 2 × 縦 4 点に分割した位置です。`Progress` の値は 0〜1 です。`Batch` は Fill、Text、Line、Progress をまとめて送信します。1 回あたり 16,384 命令、UTF-8 は合計 1 MiB までで、コア側にも処理量の上限があります。
- 入力のデコードには `var p tidal.Parser` を作り、読み取ったバイト列を `p.Feed(data, emit)` に渡します。単独の Esc を確定するには 35 ms 程度の無入力後に `p.Timeout(emit)` を呼びます。emit は `func(tidal.Event)` です。PasteByte のデータはキー操作として実行せず、上限付きバッファに集めます。`Parser` 単体を使う場合は、端末の raw モード、マウス報告、ペースト報告の有効化、復帰をホスト側で管理します。

[実行例](../bindings/go/cmd/demo/main.go) と [テスト](../bindings/go/tidal_test.go) を同梱しています。

## 共有ライブラリでのビルドと確認

`undefined symbol: tidal_hint_guide` と表示された場合は、実行時に OS が選んだライブラリを確認し、リンク時と同じビルドを読み込むようにします。古いライブラリも ABI 1 と表示されますが、この関数を含まない場合があります。

共有リンクにはフル SDK の `bindings/go` を使い、`-tags tidal_static` を外します。フル SDK の Linux x86-64 版では、ルートから次のように実行します。Linux ARM64 では `linux-arm64` に、macOS ARM64 では `DYLD_LIBRARY_PATH` と `macos-arm64` に置き換えます。

```sh
export LD_LIBRARY_PATH="$PWD/dist/linux-x64/lib"
cd bindings/go
export CGO_ENABLED=1 GOTOOLCHAIN=local GOPROXY=off
go test -count=1 ./...
go run ./cmd/counter
go run ./cmd/pick
```

ソースからのビルドでは、最初にルートで `zig build native -Doptimize=ReleaseSafe` を実行し、上の `dist/linux-x64/lib` を `zig-out/lib` に変更します。探索パスには開発用シェルで信頼できるディレクトリだけを指定します。ABI 番号が同じでも旧版のライブラリでは新しい関数が不足するため、ヘッダーとライブラリはバインディングと同じ版を使用します。

以下は同じシェルで `bindings/go` から実行する追加の検査です。競合検出は Go 側が対象です。

```sh
go vet ./...
go test -race ./...
# Go 1.21 以降
GOEXPERIMENT=cgocheck2 go test -count=1 ./...
# Go 1.20 では上の行の代わりにこちらを使用
GODEBUG=cgocheck=2 go test -count=1 ./...
go test -bench=BenchmarkParser -benchmem
```

入力パーサーのベンチマークは ASCII、日本語、上矢印、ペーストを含む短い入力を繰り返し、デコードしたイベントを数えます。初期化後の Go ヒープ割り当てはこの条件で 0 allocs/op でした。描画や出力バッファのコピーは測定の対象外です。
