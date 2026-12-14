# クリックとドラッグを区別する

[English](GESTURES.md) · [Zig の実装](../src/gesture.zig) · [言語間の比較](../tests/gesture_parity.py) · [Inspect を試す](INSPECT.ja.md)

[Inspect](../examples/inspect_view.zig) では、クリックすると色を読み取り、もう一度同じ場所をクリックすると拡大します。ドラッグすると表示範囲を移動できます。最初のクリックでボタンを離した瞬間に、色を表示できます。

操作対象ごとに `Gesture` を 1 個持ち、描画時に**実際に見えている矩形を端末の絶対座標で**渡します。ボタンを押している間は、ポインターが矩形の外に出てもイベントを渡し続けます。キー入力、フォーカスの変化、貼り付け開始も渡してください。判定のためのタイマー処理やヒープ確保は不要です。

```zig
const ui = @import("tidal");
const t = @import("std").testing;

fn mouse(kind: ui.input.MouseKind, x: usize) ui.input.Event {
    return .{ .mouse = .{ .x = x, .y = 3, .kind = kind, .button = .left } };
}

test "zoom on a double click, pan on a drag" {
    var g = ui.Gesture{};
    _ = g.sync(.{ .x = 5, .y = 2, .w = 24, .h = 8 });

    try t.expectEqual(.pressed, g.handle(mouse(.press, 8), 10));
    try t.expectEqual(.clicked, g.handle(mouse(.release, 8), 40));
    try t.expectEqual(1, g.clicks);
    _ = g.handle(mouse(.press, 8), 200);
    try t.expectEqual(.clicked, g.handle(mouse(.release, 8), 230));
    try t.expectEqual(2, g.clicks);

    _ = g.handle(mouse(.press, 9), 900);
    try t.expectEqual(.dragged, g.handle(mouse(.move, 12), 912));
    try t.expectEqual(.released, g.handle(mouse(.release, 40), 940));
    try t.expect(!g.held and g.clicks == 0);
}
```

実際の入力では、イベントを受け取るごとに単調増加する時計を読み、ミリ秒単位の整数を渡します。たとえば `var clock = try std.time.Timer.start();` で一度だけ時計を起動し、`handle` に `clock.read() / std.time.ns_per_ms` を渡します。描画が長く止まっている場合、最後に描画したフレームの時刻は入力時刻として使えません。

| 結果 | 独自のコントロール側で行う処理 |
| --- | --- |
| `pressed` | 操作の開始点と現在の値を保存します。`clicks` はまだ仮の回数です。 |
| `dragged` | 開始点を基準にプレビューを更新します。 |
| `released` | **ボタンを離した座標**でドラッグを確定し、履歴に 1 回記録します。素早いドラッグでは途中の移動通知が届かないことがあります。 |
| `clicked` | `clicks` を読みます。1 回目で行を選択し 2 回目で詳細を開くなど、前の処理に続けて行える操作を割り当てます。 |
| `cancelled` | プレビューを破棄して保存した値を復元します。`sync` の戻り値も確認します。キャンセルのきっかけになったキーは他の処理でも使えます。 |
| `ignored` | この操作のための再描画は不要です。他の処理にイベントを渡せます。 |

左ボタンで操作を始めます。隣のセルへ移るか、同じセルでも縦または横に 3 ピクセルを超えて動くと、元の位置に戻ってもドラッグとして扱います。ボタン名のない解放通知も受け付けます。ボタンを押していない**移動通知**が届いたとき、フォーカスを失ったとき、キーを押したとき、貼り付けを始めたとき、入力の精度や表示領域が変わったときにはキャンセルします。同じ位置で対象を入れ替えるときは `cancel()` で操作とクリック回数をリセットします。

2 回目と 3 回目は前回と同じセル、修飾キー、入力精度で、ピクセル移動量が許容範囲内にあることが条件です。前のボタン解放から次に押すまでの間隔は既定で 400 ミリ秒以内です。4 回目は 1 回目として数えます。`repeat_ms` を 0 にすると連続クリックをまとめません。`slop_px` はピクセル単位の許容範囲です。利用者の設定があればそれに合わせてください。

## 言語ごとの呼び出し方

| 言語 | 初期化 | 領域を渡す | 入力を渡す |
| --- | --- | --- | --- |
| Zig | `var g = ui.Gesture{};` | `g.sync(area)` | `g.handle(ev, now_ms)` |
| C | `tidal_gesture_init(&g, 400, 3)` | `tidal_gesture_sync(&g, &area)` | `tidal_gesture_event(&g, words, pixel, now_ms)` |
| Rust | `Gesture::default()` | `g.sync(area)?` | `g.handle(ev, now_ms)?` |
| Go | `var g tidal.Gesture` | `g.Sync(area)` | `g.Handle(ev, nowMS)` |
| Python | `Gesture()` | `g.sync(x, y, w, h)` | `g.handle(ev, now_ms)` |
| JS / TS | `ui.gesture()` | `g.sync(region)` | `g.handle(ev, nowMs)` |

C では `tidal_gesture g` を用意します。不正なイベントや矩形で `UINT32_MAX` が返るので確認してください。Rust でピクセル座標が分かる場合は `handle_with_pixels` を使います。Go は時刻の後にピクセル情報を渡すことができ、判定結果とエラーを返します。JavaScript と TypeScript では `Math.floor(performance.now())` など、安全に表せる非負の整数を渡します。設定名は `repeatMs` と `slopPx` です。

通常の確定ボタンには[ボタン解放時の処理](ACCESSIBILITY.md#allow-a-click-to-be-cancelled)が使えます。独自の画像描画では [PaneMap](PANES.ja.md) で入力を画像座標に変換できます。主要な操作はキーボードでも使えるようにしましょう。[Inspect](INSPECT.ja.md) では `+`、`-`、`0` でも拡大、縮小、全体表示ができます。
