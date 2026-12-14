# 重なった地図のピンを描き、クリックで選ぶ

[English](VECTOR.md) · [画像ペイン](PANES.ja.md) · [曲線や折れ線への吸着](VECTOR-QUERIES.ja.md) · [Zig API](../src/vector.zig) · [C API](../include/tidal_pixels.h)

<img src="vector-pins.png" width="96" height="104" alt="青緑色のピンと、その手前に重なるオレンジ色のピン">

同じ形のピンを2本、地図に重ねて置きます。手前の小さなオレンジ色のピンを押すと、そのピンを選べます。中央の四角い穴を押すと、奥に見えている青緑色のピンを選べます。

ピンの形はローカル座標で一度だけ `ui.vector.Path` に組み立て、位置や大きさ、色をピンごとに指定します。**描く順番は奥から手前、当たり判定は手前から奥**です。描画と判定に同じ塗りと線の設定を渡しておくと、ピンを動かしたときに選択範囲も一緒に動きます。

## サンプルを実行する

リポジトリのルートに次のコードを `pins.zig` として保存し、Zig 0.14.1 と POSIX シェルで下のコマンドを実行します。テストに端末は不要です。2つ目のコマンドで 48 × 52 ピクセルの RGB 画像を `pins.png` に書き出します。

```zig
const std = @import("std");
const ui = @import("tidal");
const v = ui.vector;

fn makePin(storage: []v.Vertex) !v.Path {
    var p = v.Path.init(storage);
    p.tolerance = 0.125;
    try p.moveTo(0, 18);
    try p.quadraticTo(-10, 6, -10, 0);
    try p.cubicTo(-10, -13, 10, -13, 10, 0);
    try p.quadraticTo(10, 6, 0, 18);
    try p.close();

    try p.moveTo(-3, -3);
    try p.lineTo(3, -3);
    try p.lineTo(3, 3);
    try p.lineTo(-3, 3);
    try p.close();
    return p;
}

const pins = [_]v.Fill{
    .{ .transform = (v.Transform{}).scaled(1.5, 1.5).translated(20, 20), .color = 0x64ced3 },
    .{ .transform = (v.Transform{}).translated(32, 20), .color = 0xffb56b },
};

fn outline(pin: v.Fill) v.Stroke {
    return .{ .transform = pin.transform, .width = 1.5, .color = 0xfff3dc };
}

fn draw(c: ui.raster.Canvas, path: *const v.Path) !void {
    c.clear(0x172330);
    for (pins) |pin| {
        try path.fill(c, pin);
        try path.stroke(c, outline(pin));
    }
}

fn pick(path: *const v.Path, x: f32, y: f32) !?usize {
    var i: usize = pins.len;
    while (i > 0) {
        i -= 1;
        const pin = pins[i];
        if (try path.contains(x, y, pin)) return i;
        if (try path.containsStroke(x, y, outline(pin))) return i;
    }
    return null;
}

pub fn main() !void {
    var storage: [128]v.Vertex = undefined;
    const path = try makePin(&storage);
    var rgb: [48 * 52 * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(48, 52, &rgb);
    try draw(surface.canvas(), &path);
    try ui.png.encode(std.io.getStdOut().writer(), surface.image());
}

test "pick the visible pin" {
    var storage: [128]v.Vertex = undefined;
    const path = try makePin(&storage);
    var rgb: [48 * 52 * 3]u8 = undefined;
    const surface = try ui.raster.Surface.init(48, 52, &rgb);
    try draw(surface.canvas(), &path);

    try std.testing.expectEqual(pins[0].color, surface.image().pixel(32, 20));
    try std.testing.expectEqual(@as(?usize, 0), try pick(&path, 32.5, 20.5));
    try std.testing.expectEqual(@as(?usize, 1), try pick(&path, 27.5, 20.5));
    try std.testing.expectEqual(@as(?usize, 1), try pick(&path, 42.5, 20));
    try std.testing.expect(try pick(&path, 0, 0) == null);
}
```

```sh
zig test -j1 --dep tidal -Mroot=pins.zig -Mtidal=src/root.zig
zig run -j1 --dep tidal -Mroot=pins.zig -Mtidal=src/root.zig > pins.png
```

| 画像上の座標 | 選ばれるピン | 理由 |
| --- | --- | --- |
| (32.5, 20.5) | 青緑、添字 0 | 四角い穴から奥のピンが見えます。テストではこの位置の RGB 値も確認します。 |
| (27.5, 20.5) | オレンジ、添字 1 | 両方の塗りに含まれるので、手前のピンが優先されます。 |
| (42.5, 20) | オレンジ、添字 1 | 塗りの外側に 0.5 ピクセル離れていても、幅 1.5 ピクセルの線に含まれます。 |
| (0, 0) | `null` | 背景です。 |

## 描画と当たり判定を合わせる

- **輪郭**　輪郭は `moveTo` または [円弧](PAINTS.ja.md) で始めます。直線には `lineTo` を使います。ベジェ曲線は `quadraticTo` に制御点を1個、`cubicTo` に2個渡し、最後に終点を指定します。塗りでは開いた輪郭も自動的に閉じます。線の両端をつなぐには `close()` を呼びます。
- **穴**　既定の `.even_odd` では四角形をどちら向きに描いても穴が開きます。`.non_zero` で穴を開けるには、外周と逆向きに四角形を描きます。`contains` に渡す `Fill` にも同じ規則を使います。
- **変換**　穴の中心がローカル座標の原点です。奥のピンはこの点を中心に拡大してから、中心を (20, 20) に移動します。変換は記述順に適用します。右が x の正方向、下が y の正方向です。`rotated` の角度はラジアンで、正の値で時計回りに回転します。線端と結合部は丸く、線幅は描画先のピクセル数で指定します。パスを拡大しても線幅は一定です。
- **表示範囲**　`contains` は塗りを、`containsStroke` は境界を含む線を判定します。どちらもクリップ、透明度、アンチエイリアスの濃さを考慮しません。`pick` を呼ぶ前にクリップ範囲外のクリックを除き、非表示の図形は判定から外します。半透明の図形を通して奥を選べるかどうかはアプリ側で決めます。

[端末の画像ペイン](PANES.ja.md)では、まずポインターの位置を **RGB 画像上の座標**に変換します。ペインの左上を原点にして、表示時の拡大縮小を考慮します。たとえば 48 × 52 の画像を 96 × 104 ピクセルの領域いっぱいに表示した場合は、ペイン内の x と y をそれぞれ 2 で割ります。中央寄せで余白がある場合は、先に余白のクリックを除きます。拡大や移動に [`ui.image.Viewport`](../src/viewport.zig) を使う場合は、`pixelAt` で範囲外を除き、`unproject` で小数部分を含む座標を求められます。ピンごとの変換はパス側で適用します。

ピクセル (32, 20) の中心は (32.5, 20.5) です。セル単位でしか位置がわからない端末では、セルの中心を目安にします。セルより小さい図形はキーボードでも選べるようにしておきましょう。

## バッファを再利用する

`Path.init` は頂点配列を借ります。使用中は配列を同じアドレスに保持し、別の処理から書き換えないでください。関数内のローカル配列で作ったパスを返すと、戻った時点で参照先が無効になります。この例では呼び出し側が配列を持ちます。アプリではフレームをまたいでパスを保持し、変換だけを更新できます。`reset()` を呼ぶと、配列と許容誤差を保ったまま形を作り直せます。

`Surface.init` は行優先で隙間なく並んだ RGB24 バイト列を借ります。未初期化の領域に色を合成する前に、描画面全体をクリアします。`surface.image()` の使用中もバイト列を保持してください。端末のセルに直接描くには `surface.image().draw(cell_canvas, .contain, 0x172330)` を使います。

- 曲線は**追加した時点**で折れ線になります。先に `path.tolerance` を指定します。既定値はパス座標で 0.2、範囲は 0.001～4,096 です。最大4倍に拡大する場合、表示上の誤差を約 0.2 ピクセルに抑えるには 0.05 が目安です。後で値を変えても、新たに追加する曲線にだけ適用されます。
- `path.len` は展開後の頂点数です。上限は配列の長さと 1,024 の小さい方です。配列に収まらない場合は `error.PathFull`、分割の深さが上限の 12 に達しても近似できない場合は `error.CurveTooComplex` になります。失敗した曲線を追加する前の形は残ります。上限の範囲内で配列を大きくするか、曲線を簡略化してから再試行します。
- 座標は変換の前後とも絶対値が 1,048,576 以下の有限値、線幅は 0 より大きく 16,384 以下です。Zig では色を `0xRRGGBB`、不透明度を `alpha` に 0～255 で指定します。

Zig のパス描画は、呼び出し側のバッファとスタック上の作業領域を使います。各行を縦に8分割してサンプリングし、横は 1/256 ピクセル単位で被覆率を積算します。極端に細い水平線はサンプル位置の間に入って見えなくなることがあります。線の見た目を変えずにクリックしやすくするには、`containsStroke` に渡す線幅だけを広げます。

## ほかの言語で同じ形を扱う

各バインディングでは1パスにつき命令は 1～1,024 個、展開後の頂点は最大 1,024 個です。SDK に同梱された対応するピクセル描画用バイナリを使います。[言語間の比較テスト](../tests/image_parity.py)では、同じ形に同じ変換を適用し、RGB バイト列と当たり判定の結果を比較します。

| 使用例 | パスの管理 |
| --- | --- |
| [C](../tests/image_parity/main.c) | `tidal_pixels_path_create` が形状をコピーします。`NULL` を確認し、成功したら使用後に一度だけ `tidal_pixels_path_destroy` を呼びます。 |
| [Rust](../bindings/rust/README.md#reuse-a-vector-path) | `pixels` 機能を有効にします。`VectorPath` が展開後の形状を所有し、ドロップ時に解放します。 |
| [Go](../bindings/go/README.md#draw-and-hit-test-a-vector-path) | `tidal_pixels` タグ付きでビルドし、生成に成功したらパスを管理する関数で `defer pin.Close()` を指定します。 |
| [Python](../bindings/python/README.md#draw-and-hit-test-reusable-paths) | 作成したスレッドで `with VectorPath(commands) as path:` を使います。パスと描画面には同じライブラリを使います。 |
| [JavaScript](../bindings/js/README.md#draw-and-hit-test-a-reusable-path) | `surface.path(commands)` はその描画面の Wasm インスタンスに属します。早めに解放するには `path.destroy()` を呼びます。描画面を破棄するとパスも解放されます。 |
| [TypeScript](../tests/image_parity/path.mts) | `satisfies readonly PathCommand[]` で命令の配列を型チェックできます。パスの管理は JavaScript と同じです。 |
