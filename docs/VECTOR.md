# ベクターパスでアイコンを描く

`ui.vector.Path` は、直線と2次・3次ベジェ曲線を組み合わせて、任意の輪郭を作ります。輪郭は一度組み立て、色、位置、回転、縮尺だけをフレームごとに変えられます。描画先は `ui.raster.Canvas` です。

## 透明な穴のあるしずく

次のコードは `const ui = @import("tidal");` を宣言した Zig ファイルに追加できます。96 × 96 ピクセルの RGB24 バッファを描き、クリック位置を指定して、しずくの内側にあるかを調べます。穴の位置では背景が透け、判定も false になります。

```zig
pub fn droplet(bytes: []u8, x: f32, y: f32) !bool {
    const v = ui.vector;
    const surface = try ui.raster.Surface.init(96, 96, bytes);
    const c = surface.canvas();
    c.clear(0x101524);
    var storage: [128]v.Vertex = undefined;
    var path = v.Path.init(&storage);
    try path.moveTo(0, -30);
    try path.cubicTo(7, -17, 22, -5, 22, 7);
    try path.cubicTo(22, 34, -22, 34, -22, 7);
    try path.cubicTo(-22, -5, -7, -17, 0, -30);
    try path.close();

    try path.moveTo(-8, 6);
    try path.quadraticTo(0, -9, 8, 6);
    try path.quadraticTo(0, 21, -8, 6);
    try path.close();

    const transform = (v.Transform{}).scaled(1.2, 1.2).rotated(0.2).translated(48, 48);
    const fill_style = v.Fill{ .transform = transform, .color = 0x53d7c4 };
    try path.fill(c, fill_style);
    try path.stroke(c, .{ .transform = transform, .width = 1.5, .color = 0xe3fff9 });
    return path.contains(x, y, fill_style);
}

test "droplet" {
    const std = @import("std");
    var pixels: [96 * 96 * 3]u8 = undefined;
    try std.testing.expect(try droplet(&pixels, 48, 33));
    try std.testing.expect(!try droplet(&pixels, 46, 55));
}
```

`pixels` は行優先の R、G、B の並びです。端末のセルに合成するときは、元のバッファを保持したまま `surface.image().draw(cell_canvas, .contain, 0x101524)` を使います。セルと画像で座標の単位が変わるので、クリック位置も表示矩形に合わせてピクセルに変換してください。[画像出力ガイド](IMAGES.md) では端末への直接出力を説明しています。

## 組み立て方

| 呼び出し | 動作 |
| --- | --- |
| `moveTo(x, y)` | 新しい輪郭の始点を追加します。 |
| `lineTo(x, y)` | 現在位置から直線を追加します。 |
| `quadraticTo(cx, cy, x, y)` | 制御点1個のベジェ曲線を追加します。 |
| `cubicTo(cx, cy, dx, dy, x, y)` | 制御点2個のベジェ曲線を追加します。 |
| `close()` | 始点へ戻る線で輪郭を閉じます。次の輪郭は moveTo から始めます。 |
| `reset()` | 配列と許容誤差を維持して、すべての輪郭を消します。 |

- 座標と幅は f32、色は `0xRRGGBB`、`alpha` は 0〜255 です。色と透明度の既定値は白と255です。
- 塗りは開いた輪郭も始点まで閉じます。`.rule = .even_odd` は既定で、輪郭の向きにかかわらず交互に穴を開けます。`.non_zero` は輪郭の向きを考慮し、巻き数が0の領域を空けます。
- 線端と結合部は丸く、太さは描画先のピクセル数です。変換で図形を大きくしても一定です。同じ stroke 呼び出しの中で重なった線は被覆範囲を合わせてから一度だけ合成します。
- `Transform` の操作は記述した順に適用します。左上が原点で、右と下を正とします。角度はラジアンで、正の回転は時計回りです。回転の中心を指定するには、中心を一度原点に移動し、回転後に元の位置まで移動します。
- `contains(x, y, fill_style)` は変換後の輪郭を使って塗り領域の内外を調べます。アンチエイリアスの濃さ、線幅、透明度、クリップは判定に含みません。クリップ内の入力に限定したい場合は先にアプリ側で座標を絞ってください。

## 精度とメモリ

1パスは、渡した配列の長さと 1,024 のうち小さい方を上限とします。曲線は再帰深度12までの適応分割で線分に展開します。`path.tolerance` は展開前に設定する許容誤差で、既定値はパス座標の0.20、範囲は0.001〜4,096です。拡大率が4倍なら0.05を目安にしてください。展開した頂点は `path.len` 個あります。

座標の絶対値は変換の前後とも 1,048,576 以下です。線幅は0より大きく 16,384 以下です。始点がない場合は NoCurrentPoint、容量不足は PathFull、分割上限を超える場合は CurveTooComplex を返します。失敗した曲線の途中までの頂点は破棄され、直前のパスが残ります。

描画では各行を縦に8分割し、横は1/256ピクセル単位で被覆率を積算します。極端に細い水平線はサンプル位置によって薄くなることがあります。ヒープ領域は確保しません。描画時の作業配列には合計約52 KiBのスタック領域を使います。呼び出し側の頂点配列と描画面は別途必要です。パスの使用中は頂点配列を保持し、同じ配列を別のパスから同時に書き換えないでください。

`zig test src/vector.zig` で、しずくの描画とヒットテスト、穴、透過、変換、曲線の容量不足、重なった線の被覆率などを検証できます。
