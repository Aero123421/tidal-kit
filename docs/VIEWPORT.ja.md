# 画像を拡大して色を拾う

[English](VIEWPORT.md) · [画像の配置](PANES.ja.md) · [Python の実装](../bindings/python/sample_color.py) · [座標変換](../src/viewport.zig)

![4 倍に拡大した鯉の赤い部分。十字の中心は原画の 610,410 で、端末に #E94E29 と RGB 233 78 41 が表示されている](sample-color.png)

[原画の PNG](../examples/review/desktop.png) は画像編集アプリのスクリーンショットです。鯉やメニュー、スライダーまでが画像に含まれます。十字の印と上下の操作欄は Kitty 上で実行した Python の色選択ツールです。Zig 0.14.1 と Python を用意し、リポジトリのルートで試せます。

```sh
zig build native pixels -Doptimize=ReleaseSafe
python3 bindings/python/sample_color.py examples/review/desktop.png
python3 bindings/python/sample_color.py examples/review/desktop.png --at 610 410
```

- **位置を選ぶ**にはクリックまたはドラッグします。矢印キーなら原画の 1 ピクセルずつ、修飾キーを送れる端末では Shift を押しながら 10 ピクセルずつ移動できます。
- **拡大・縮小**は調べたい場所にポインターを置いてホイールを回すか、選択中の位置で `+` と `-` を使います。`0` で全体を表示します。上段の倍率は全体表示を 1 倍とした値です。幅があれば RGB の各値も並びます。
- **Enter** で端末を元に戻し、選んだ色を 1 行出力します。`color=$(python3 bindings/python/sample_color.py examples/review/desktop.png)` でシェル変数に渡せます。操作用の端末が必要です。**q** または **Esc** で取り消すと、何も出力せず終了コード 1 を返します。
- **スクリプトから使う**場合は `--at X Y` で位置を渡すと、端末なしで同じ色が取れます。上の最後のコマンドは `#E94E29` を出力します。原点は左上の `(0, 0)` です。この例では透過部分を白に合成します。

通常の文字端末や `NO_COLOR` 設定時にも、選択位置の `+` と色コードが残ります。高精細な画像とピクセル単位のポインター入力を扱えるローカル端末では、同じ文字セル内の隣り合うピクセルを選び分けられます。[疑似端末のテスト](../tests/python_app.py) は両方の表示モードで動作を確かめ、パイプへの出力、余白のクリック、拡大中のリサイズも検証します。

## 表示とクリックの座標をそろえる

ビューポートが持つのは寸法、原画上の中心、倍率です。原画と描画先は別に持ち、描画先を再利用します。表示もクリック判定も注釈の位置も、同じビューポートから求めます。

1. **表示領域を測る。** [画像の計測結果](PANES.ja.md) から上限調整済みのラスター寸法を取り、描画先とビューポートをこの大きさにします。描画先をクリアし、原画を描いて `stretch` で端末に渡します。縦横比を合わせる処理が 1 回で済みます。
2. **座標を換算する。** 最後に描いた領域とラスターの寸法を `ui.image.PaneMap.init(area, raster_size)` で記録します。`map.pointer(mouse, .inside)` は通知されたピクセルまたはセルの中心を、ラスター内の座標に変換します。ドラッグ中は `.clamp` で端に収めるか、`.free` で領域外まで追跡できます。ビューポート自体がラスター内でずれていれば、その分を引きます。
3. **原画を調べる。** `pixelAt(u, v)` は余白や領域外では該当なしを返します。重なったメニューやクリップで隠れている部分は先に除外してください。縮小表示では周囲の色が混じるため、色は元画像のピクセルから取ります。
4. **印を追従させる。** 原画の `(x, y)` の中心を `project(x + 0.5, y + 0.5)` で表示位置に戻せます。ドラッグの移動量は描画先のピクセル単位です。倍率は 1〜8,192 で、画像の端に達するまで指定した点を固定して拡大します。リサイズ時は倍率を保ち、中心を表示可能な範囲に収めます。

## 端末を開かずに確かめる

次のコードをリポジトリのルートで `pick.zig` に保存し、`zig test --dep tidal -Mroot=pick.zig -Mtidal=src/root.zig` を実行します。2 × 1 の画像を 8 × 8 の領域に収め、余白の色を確かめた後、ポインターの位置を指定して拡大します。

```zig
const testing = @import("std").testing;
const ui = @import("tidal");

test "the right pixel stays selectable under zoom" {
    const data = [_]u8{ 0x18, 0x39, 0x56, 0xe9, 0x4e, 0x29 };
    const src = try ui.image.Image.init(2, 1, &data);
    var storage: [8 * 8 * 3]u8 = undefined;
    const dest = try ui.raster.Surface.init(8, 8, &storage);
    const c = dest.canvas();
    var view = try ui.image.Viewport.init(.{ .w = 2, .h = 1 }, .{ .w = 8, .h = 8 });
    c.clear(0x101419);
    try c.drawView(src, view, 0, 0, .auto, 255);
    try testing.expect(view.pixelAt(.{ .x = 4.5, .y = 0.5 }) == null);
    try testing.expectEqual(@as(u32, 0x101419), dest.image().pixel(4, 0));

    const pane = try ui.image.PaneMap.init(.{
        .x = 4, .y = 2, .w = 8, .h = 8,
    }, view.target);
    const mouse = pane.pointer(.{
        .x = 9, .y = 5, .kind = .press, .button = .left,
    }, .inside).?;
    view.zoomAt(2, mouse);
    const hit = view.pixelAt(mouse).?;
    try testing.expect(hit.x == 1 and hit.y == 0);
    try c.drawView(src, view, 0, 0, .nearest, 255);
    try testing.expectEqual(src.pixel(hit.x, hit.y), dest.image().pixel(5, 3));
}
```

## 各言語での呼び方

| 言語 | 作成 | 判定 | 描画 | 色の取得 | 原寸 PNG |
| --- | --- | --- | --- | --- | --- |
| Zig | `image.Viewport.init` | `pixelAt` | `raster.Canvas.drawView` | `Image.pixel` | `png.decodeExact` |
| C | `tidal_image_view` | `view_pixel_at` | `draw_view` | `color_at` | `load_png_status` + `TIDAL_PNG_EXACT` |
| Rust | `ImageViewport::new` | `pixel_at` | `draw_view` | `color_at` | `load_png_exact` |
| Go | `NewImageViewport` | `PixelAt` | `DrawView` | `ColorAt` | `LoadPNGExact` |
| Python | `ImageViewport` | `pixel_at` | `draw_view` | `color_at` | `load_png_exact` |
| JS / TS | `source.viewport` | `pixelAt` | `drawView` | `colorAt` | `loadPNGExact` |

C は `tidal_pixels_view_init` で初期化し、表中のほかの関数名には `tidal_pixels_` を付けます。`TIDAL_PNG_EXACT` では幅と高さの上限を両方 0 にします。成功とエラーの戻り値は[ヘッダー](../include/tidal_pixels.h)にあります。JavaScript では `source.layer(w, h)` で描画先を作ると Wasm インスタンス間のコピーを省けます。使い終えたら原画と描画先をそれぞれ破棄します。

**補間方法**の既定値は、縮小時には面積に応じて色を平均し、拡大時にはピクセルの境界を保ちます。ドット絵や分類マスクは nearest、双線形補間には linear を使います。アルファ値で重ねる濃さを調整できます。画像の大きさが変わるときは余白も明示的にクリアします。

**原寸で読み込める範囲**はインターレースなしの静止 8 ビット PNG、入力 16 MiB、各辺 8,192、総画素数 8,388,608 までです。原寸を保てない場合は以前の画像を残したままエラーを返します。透過部分は背景色に合成されます。言語をまたいで比較するときは背景色をそろえてください。[画像差分の確認ツール](INSPECT.ja.md) でもこのデコーダーを使います。
