# 端末の文字と高精細な画像を同じ画面に置く

[English](PANES.md) · [スクリーンショットの比較](INSPECT.ja.md) · [拡大と色の取得](VIEWPORT.ja.md) · [図形の描画](RASTER.md) · [端末への転送](PRESENTER.md)

ファイル名や入力欄、キーの案内には端末の文字を使い、その間に写真やグラフを置けます。画像を送れる端末では細かな線まで表示し、通常の端末ではブロック文字に切り替わります。画面の構造と操作方法は共通です。

![Kitty で架空の海岸遊歩道の変更を比較している様子](inspect.png)

## PNG を表示する

[英語版の完全なサンプル](PANES.md#start-with-a-borrowed-image)を Zig スターターのメインファイルに貼り、同じディレクトリに `preview.png` を置きます。読み込めるのはインターレースなし、各成分8ビットの静止PNGです。リサイズのたびに読み直す必要はありません。

```zig
const pane = c.view(.{ .w = c.w, .h = c.h -| 1 });
frame.image(pane, self.photo, .{ .background = 0x10242e });
```

最下行を操作案内に残します。`ui.run` はセルで描画し、`ui.panes.run` は端末の状況を見て画像転送を選びます。明示的にセルを使うなら後者に `.protocol = .cells` を渡します。`.standalone = true` はPOSIXのシグナルをアプリ自身で管理できる単体CLI向けです。

グラフなどを描く場合はレイアウトの直後に `frame.measureImage(pane)` を呼びます。空の領域では `null` が返ります。描画用の画像は **raster_w × raster_h** で確保し、寸法が変わるまで使い回します。この画像を `.fit = .stretch` で表示すると、ペインの縦横比に沿って描画できます。

`kind` は実測値の `.measured`、1 セルを 8 × 16 ピクセルと見積もった `.estimated`、文字による表示の `.cells` のいずれかです。10 列 3 行のペインの例では、1 セルが 10 × 21 ピクセルとわかっていれば 100 × 63、文字表示なら 40 × 24 の画像を使います。各辺の上限は 4,096、総画素数の上限は 1,048,576 です。表示寸法の `w` と `h` はこの上限を超えることがあります。文字数が変わらなくてもフォントの変更で実寸が変わるので、描画ごとに確認します。

[Zig の比較画面](../examples/inspect_view.zig)、[Rust](../bindings/rust/examples/pixels.rs) と [Go のグラフ](../bindings/go/cmd/pixels/main.go)がこの方法を使います。C は `tidal_measure_image`、Rust と Python は `measure_image`、Go は `MeasureImage`、JS と TypeScript は `measureImage` で取得できます。

![57 列の Kitty で表示した Go のグラフ。選択した時刻に丸い印を表示する](go-chart.png)

| 言語 | 画像を自動選択する設定 | 描画 |
| --- | --- | --- |
| [Zig](../examples/inspect_view.zig) | `ui.panes.run(a, &model, .{})` | `frame.image` |
| [C11](../include/tidal.h) | DRAW ごとにサイズを合わせてから `tidal_app_images(app, ctx, TIDAL_IMAGES_AUTO)` | `tidal_draw_rgb` |
| [Rust](../bindings/rust/examples/pixels.rs) | `App::image_protocol` で `ImageProtocol::Auto` を返す | `ui.draw_rgb` |
| [Go](../bindings/go/cmd/pixels/main.go) | `ImageProtocol()` で `tidal.ImagesAuto` を返す | `ui.DrawRGB` |
| [Python](../bindings/python/preview.py) | `App(images="auto")` | `ui.draw_rgb` |
| [JavaScript・TypeScript](../bindings/js/README.ja.md) | `runApp` に `images: "auto"` を渡す | `ui.drawRGB` |

入力は左上から行順に詰めた RGB24 です。1ピクセルに赤・緑・青の順で3バイトを使います。バッファーは描画関数から戻った時点で再利用できます。手元にあるRGBをそのまま使う場合、追加の描画ライブラリは不要です。図形・影・半透明合成・プロポーショナルフォントが必要なときは [PixelSurface](PIXELS.md) を使います。

## レイアウトと重なり

1. 描画先はセルで指定します。まず画面内に切り詰めてから、全体を収める `contain`、中央を切り抜く `cover`、縦横を独立して合わせる `stretch` のいずれかを適用します。
2. 毎回、表示中の画像を背面から順に指定します。メニューやラベルは最後に描きます。隠れた部分は、メニューを閉じて描き直すと元に戻ります。
3. アプリのループに出力を任せます。毎回同じ順番で指定すれば、内容が同じ画像を再転送せずに済みます。セルも画像も変わらないフレームは0バイトです。ネイティブ版は画面実寸とセル境界が正確に合うとき、変更されたタイルだけを転送できます。
4. 端末を開かないテストではセル表示になります。描画中のスナップショットや直接のレンダリングも、そのフレームの画像をセルに確定します。すでに画像転送した後のグリッドには文字の層だけが残ります。ピクセル単位の比較には元のRGBや `ui.png.encode` を使います。

入力の上限は各辺8,192ピクセル、合計16,777,216ピクセルです。1画面で高精細に描ける画像は最大8枚です。1枚の転送は各辺4,096、合計1,048,576ピクセル以内に抑えます。再サンプリングした画像は、セル表示用に最大65,536セルを別に保持します。上限を超える場合や一時領域を確保できない場合はセルを使います。転送に使った領域は次のフレームで再利用します。

## 画像に文字を重ねる

![Inspect の操作一覧。枠の外では地図の等高線や遊歩道がそのまま見える](inspect-help.png)

[Inspect](INSPECT.ja.md) で **?** を押すと、操作一覧の上下左右に地図が残ります。Kitty では、端末が保持する画像の表示範囲を変えます。[SIXEL](SIXEL.md) では、画像全体と同じ色表で各部分を送ります。同じ不透明な枠の中で文字だけを書き換える場合、通常は画像を送り直しません。

隣接する行のうち、見えている範囲の両端が一致するものをまとめます。**端末に送る画像**が縦横ともにセル数で割り切れ、見える部分が 16 個以内の矩形に収まれば、高解像度を保てます。転送前に拡大縮小することがあるため、元画像とは寸法が異なる場合があります。条件に収まらない画像はそのフレームだけセル表示になり、完全に隠れた画像は取り除かれます。Zig のダイアログで背景を暗くしても、画像用に確保されたセルは変わりません。画像も暗くする場合は描画前に RGB を調整してください。

## 手元の端末で確認する

```sh
zig build inspect -Doptimize=ReleaseSafe
zig build inspect -Doptimize=ReleaseSafe -- --images=cells
```

通常のアプリはセル表示が初期値です。自動選択では、ローカルのTTYでKitty・Ghosttyを示す環境変数がある場合だけ画像を使います。端末への問い合わせは送りません。SSH・端末マルチプレクサー・判別できない端末や、空でない `NO_COLOR` が設定された環境ではセルを選びます。`kitty` の強制指定は、対応が分かっている標準入出力を使う全画面セッションに限ってください。モノクロ表示では常に明度を文字で表します。色モードの指定は画像を描く前に行います。

![通常の文字セルだけで描いた同じ地図。地名には端末の文字を使っている](inspect-cells.png)
