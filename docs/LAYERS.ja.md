# 描画済みの背景を使い回す

[English](LAYERS.md) · [描画範囲](CANVAS.ja.md) · [ピクセル表示](PANES.ja.md) · [計測コード](../bench/layers.zig)

地図の上でポインターを動かすとき、変わるのは目印の位置だけです。レンダラーは変化のないセルの送信を省きます。さらに、写真の縮小や大量の点の配置といった描画の手間も省きたいときに `Layer` が使えます。

地図を一度描き、**目印を描く前に**保存します。ポインターが動くたびに地図を復元し、新しい位置に目印を重ねます。古い目印の下にあった文字も元通りになります。

```zig
const std = @import("std");
const ui = @import("tidal");

fn makeBase(a: std.mem.Allocator) !ui.Layer {
    var grid = try ui.Grid.init(a, 18, 2);
    defer grid.deinit();
    const canvas = grid.canvas();
    _ = canvas.text(0, 0, "海岸  12 km", .{});
    _ = canvas.text(0, 1, "----+----+----+---", .{});
    return ui.Layer.capture(a, canvas);
}

test "moving a marker restores the map beneath it" {
    const a = std.testing.allocator;
    var map = try makeBase(a);
    defer map.deinit();
    var grid = try ui.Grid.init(a, 12, 2);
    defer grid.deinit();
    const pane = grid.canvas();

    for ([_]usize{ 4, 7 }) |column| {
        map.draw(pane, .{});
        pane.put(column, 1, 'X', .{ .fg = 0xff8635 });
    }
    try std.testing.expect(pane.get(4, 1).cp == '+');
    try std.testing.expect(pane.get(7, 1).cp == 'X');

    // Pan by one cell into 海. No half character at the left edge.
    pane.clear(.{});
    map.draw(pane, .{ .source_x = 1 });
    try std.testing.expect(pane.get(0, 0).cp == ' ');
    try std.testing.expect(pane.get(1, 0).cp == '岸');
}
```

## 保存するものを選ぶ

- [表示範囲](CANVAS.ja.md)に収まるセルを、色や結合文字を含めてコピーします。保存後は元データを解放できます。フォーカス、クリック判定、文字入力のカーソル、送信待ちのピクセル画像は元の画面が管理します。
- データの版、実際に表示する幅と高さ、テーマ、色モード、画像の収め方など、見た目を左右する値を覚えておきます。端末のサイズが変わっても保存内容の寸法は変わりません。行を折り返し直すときや、画像を新しい大きさに合わせるときに作り直してください。
- スクロールには `source_x` と `source_y` を**セル単位**で指定します。描画先の左上から等倍で描きます。端で切れる全角文字や、コピー元の範囲を超えた部分には背景が残るので、移動前に必要な範囲を消してください。描画先の全角文字に半分だけ上書きすると、通常の描画と同じく残り半分も消えます。
- 文字だけ重ねたいときは `skip_spaces` を有効にします。背景色付きの空白も透過します。結合文字が付いた空白は描きます。地図、グラフ、不透明なパネルでは既定のまま使ってください。
- [高解像度表示](PANES.ja.md)では、`frame.measureImage(pane)` が空なら描画を省き、`kind == .cells` のときにセルの描画結果を保存できます。ピクセルで表示するときは引き続き `frame.image` に画像を渡します。送信待ちの画像を含む範囲の保存は Zig で `error.PendingImage` になります。隣の欄は保存できます。

## メモリと寿命

このビルドでは 150 × 47 のレイヤーは 7,050 セル、169,200 バイトです。別途アロケーターの管理領域が必要です。必要な枚数だけ持ってください。ネイティブの再描画では新たなメモリを確保しません。短いラベルや軽い描画はその場で描くほうが簡単です。`zig build bench-layers -Doptimize=ReleaseSafe` で 2048 × 2048 の RGB 画像を使って初回出力のバイト列が一致することを確認し、縮小・保存・再描画を個別に計測できます。

| 使用例 | 保存 | 描画 | 解放 |
| --- | --- | --- | --- |
| [Zig](../tests/interaction_parity/main.zig) | `ui.Layer.capture` | `layer.draw` | `layer.deinit()` |
| [C と C++](../tests/interaction_parity/main.c) | `tidal_layer_capture` | `tidal_layer_draw` | `tidal_layer_destroy` |
| [Rust](../bindings/rust/README.md#reuse-a-static-cell-preview) | `capture_layer` | `draw_layer` | Drop |
| [Go](../bindings/go/README.md#cache-a-pane-as-a-layer) | `CaptureLayer` | `DrawLayer` | `Close()` |
| [Python](../bindings/python/README.md#cache-a-cell-background) | `capture_layer` | `draw_layer` | コンテキストマネージャーか `close()` |
| [JS と TS](../bindings/js/README.md#cache-a-static-background) | `captureLayer` | `drawLayer` | `destroy()` |

Zig の値や C のポインターは所有者を一つに決めます。ネイティブ版では、同じライブラリのインスタンス内であれば元の画面を閉じたあとも使えます。Python では作成したスレッドで扱います。JS と TS では、作成した Wasm の画面とその中の領域で使えます。差し替え時に破棄してください。残った分は画面を閉じたときに解放されます。
