# Go バインディング

Go 1.20 以上の cgo で、同梱の Tidal Kit C ABI を直接呼び出します。Go 側の依存は標準ライブラリだけです。対象は Linux と macOS で、対応するアーキテクチャの C コンパイラと共有ライブラリが必要です。Windows、Wasm、CGO_ENABLED=0 のビルドには対応していません。

## ビルドと確認

プロジェクトのルートで実行します。同梱のヘッダーと共有ライブラリを同じ版に揃えてください。1.2.0 で追加した `tidal_snapshot` を含む ABI 1 の共有ライブラリが必要です。バインディングはプロジェクト内の include と zig-out/lib を相対パスで参照し、Linux amd64、Linux arm64、macOS arm64 では次に同梱の dist 配下を探します。

ZIP を展開しただけの Linux x86-64 では、Zig を使わずに次のコマンドで検証できます。Linux arm64 では `linux-arm64` に置き換えます。macOS arm64 用の指定は `DYLD_LIBRARY_PATH` と `macos-arm64` です。macOS での実行は未確認です。

```sh
export LD_LIBRARY_PATH="$PWD/dist/linux-x64/lib"
cd bindings/go
CGO_ENABLED=1 GOTOOLCHAIN=local GOPROXY=off go test -count=1 ./...
```

ソースからビルドする場合は次の手順を使います。

```sh
zig build native -Doptimize=ReleaseSafe
cd bindings/go
export CGO_ENABLED=1
export GOTOOLCHAIN=local
export GOPROXY=off
case "$(uname -s)" in
  Linux) export LD_LIBRARY_PATH="$(cd ../../zig-out/lib && pwd)" ;;
  Darwin) export DYLD_LIBRARY_PATH="$(cd ../../zig-out/lib && pwd)" ;;
esac
go test ./...
go run ./cmd/demo
```

共有ライブラリだけを差し替えた場合は Go のビルドキャッシュを考慮して `go test -a -count=1 ./...` で再確認します。ライブラリ探索の環境変数は開発シェル内でのみ、信頼できるディレクトリに設定してください。デモは現在の端末の左上に 48×9 セルの画面を 1 フレーム描画します。標準出力のリダイレクトで ANSI バイト列を保存できます。

既存アプリへの組み込みでは、アプリ側の go.mod のローカル依存に次の 2 行を追加し、replace のパスを調整します。

```go
require tidal.local/kit v0.0.0
replace tidal.local/kit => ../tidal-kit/bindings/go
```

## 使用例

```go
package main

import (
    "io"
    "os"

    tidal "tidal.local/kit"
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

## 表示内容を文字列で確認する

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
- 入力のデコードには `var p tidal.Parser` を作り、読み取ったバイト列を `p.Feed(data, emit)` に渡します。単独の Esc を確定するには 35 ms 程度の無入力後に `p.Timeout(emit)` を呼びます。emit は `func(tidal.Event)` です。PasteByte のデータはキー操作として実行せず、上限付きバッファに集めます。端末の raw モード、マウス報告、ペースト報告の有効化、復帰はホスト側で管理してください。

[実行例](../bindings/go/cmd/demo/main.go) と [テスト](../bindings/go/tidal_test.go) を同梱しています。

## 確認した範囲

Linux x86-64、Go 1.23.12、gcc でテスト 7 件、Go の競合検出、cgo ポインタ検査、go vet を通過しています。別のローカル Go モジュールからの import とデモの実行も確認しました。macOS は Go バインディングの実行未確認です。Go の競合検出はネイティブライブラリ内部の競合を検出するものではありません。

```sh
go vet ./...
go test -race ./...
GOEXPERIMENT=cgocheck2 go test ./...
go test -bench=BenchmarkParser -benchmem
```

入力パーサーのベンチマークは ASCII、日本語、上矢印、ペーストを含む短い入力を繰り返し、デコードしたイベントを数えます。初期化後の Go ヒープ割り当てはこの条件で 0 allocs/op でした。描画や出力バッファのコピーは測定の対象外です。
