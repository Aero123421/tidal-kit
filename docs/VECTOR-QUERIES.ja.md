# 曲線や折れ線にポインターを吸着させる

[English](VECTOR-QUERIES.md) · [ベクター描画](VECTOR.ja.md) · [Zig API](../src/vector.zig) · [各言語の呼び出し方](VECTOR-QUERIES.md#call-the-same-queries-from-your-app)

幅 2 px の細い線を、両側に 3 px ずつ余裕を持たせて選びます。描画時と同じ変換を使い、幅 8 px の線を囲む矩形で候補を絞ります。その中で中心線までの距離が 4 px 以下なら、線上の最も近い点をドラッグの起点にします。矩形はパス、変換、判定幅のいずれかが変わるまで使い回せます。

```zig
const std = @import("std");
const v = @import("tidal").vector;

test "pick a wire and convert the drag back to local units" {
    var storage: [3]v.Vertex = undefined;
    var wire = v.Path.init(&storage);
    try wire.moveTo(0, 0);
    try wire.lineTo(10, 0);
    try wire.lineTo(10, 10);

    const view = (v.Transform{}).scaled(2, 3).translated(20, 10);
    const stroke = v.Stroke{ .transform = view, .width = 2 };
    var pick = stroke;
    pick.width += 2 * 3;
    const bounds = (try wire.strokeBounds(pick)).?;

    const pointer = v.Point{ .x = 32, .y = 13 };
    try std.testing.expect(bounds.contains(pointer.x, pointer.y));
    const snap = (try wire.nearest(pointer.x, pointer.y, view)).?;
    try std.testing.expect(snap.distance <= pick.width / 2);
    try std.testing.expectEqual(@as(usize, 0), snap.segment);

    const local = try view.inverse();
    const anchor = local.apply(snap.point);
    const drag = local.applyVector(.{ .x = 4, .y = -3 });
    try std.testing.expectApproxEqAbs(@as(f32, 6), anchor.x, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), anchor.y, 1e-5);
    try std.testing.expectEqual(v.Point{ .x = 2, .y = -1 }, drag);
}
```

Zig 0.14.1 で例を `wire.zig` に保存し、リポジトリのルートで実行します。

```sh
zig test -j1 --dep tidal -Mroot=wire.zig -Mtidal=src/root.zig
```

- `bounds` は線の中心、`strokeBounds` は線幅の半分を加えた範囲を返します。境界上の点も含みます。線分が一つもなければ、どちらも `nearest` も `null` を返します。
- `nearest` が返すのは描画面上の位置と中心線までの距離です。丸い端や継ぎ目を含めた線の外側までの距離は `max(0, distance - width / 2)` です。判定だけなら `containsStroke` が使えます。透明度やクリッピングは判定に含まれません。
- `segment` は輪郭をまたいで 0 から数えます。等距離のときは最初の線分が優先されます。明示的に閉じた辺を含み、移動や塗りつぶしのために補った辺を除きます。`t` は分割後の線分上で 0～1、長さがゼロなら 0 です。曲線を分割する精度を変えると番号も変わるため、永続的な ID には使えません。
- `inverse()` で元の座標へ戻すとき、位置には `apply`、移動量には `applyVector` を使います。逆変換が作れない場合も画面上の当たり判定は可能です。逆変換できても、極端に細く縮めていると座標の誤差が大きくなることがあります。
