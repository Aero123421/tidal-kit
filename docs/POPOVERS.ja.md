# メニューをボタンのそばに表示する

[English](POPOVERS.md) · [フォーム](COMPONENTS.md) · [配置の実装](../src/popup.zig) · [操作テスト](../src/dialog_test.zig)

端末の下端にあるボタンなら上に開き、右端のツールチップは文字が切れないように左へ寄せます。表示の基準になる部品や矩形を指定すると、端末のサイズやスクロール位置が変わっても、描画のたびに新しい位置で配置を計算できます。

## 距離の単位を切り替える

次のコードをリポジトリのルートに `units.zig` として保存し、Zig 0.14.1 で実行します。**Enter** でボタンの上にメニューが開きます。**Tab** で km と mi を切り替え、**Enter** で決定します。**Esc** またはメニューの外をクリックすると変更せずに閉じます。メニューを閉じた状態で **Esc** を押すと終了します。

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { units, km, mi });

const Route = struct {
    screen: V = .{},
    open: bool = false,
    miles: bool = false,

    pub fn event(self: *Route, ev: ui.input.Event) ui.app.Action {
        const r = self.screen.handle(self, ev);
        if (r.cancelled) {
            if (!self.open) return .quit;
            self.open = false;
        } else if (r.activated) |id| {
            if (id != .units) self.miles = id == .mi;
            self.open = id == .units;
        } else return r.action;
        return self.screen.invalidate();
    }

    pub fn draw(self: *Route, c: ui.Canvas, _: ui.app.Frame) void {
        const root = V.column(.{}, &.{
            V.text(if (self.miles) "Trail   3.1 mi" else "Trail   5.0 km").flex(1),
            V.button(.units, "Units").fixed(1),
        });
        const menu = V.Dialog{
            .anchor = .{ .control = .units },
            .placement = .{ .alignment = .end },
            .width = 14,
            .height = 4,
            .dim = 0,
            .dismiss_outside = true,
            .body = V.column(.{}, &.{ V.button(.km, "km"), V.button(.mi, "mi") }),
        };
        self.screen.drawModal(self, c, root, if (self.open) menu else null);
    }
};

pub fn main() !void {
    var route = Route{};
    try ui.run(std.heap.page_allocator, &route, .{
        .terminal = .{ .mouse = true, .focus = true, .standalone = true },
    });
}

test "changing units, resizing, then cancelling over the button" {
    const t = std.testing;
    var route = Route{};
    var s = try ui.testing.init(t.allocator, &route, 30, 9, .{});
    defer s.deinit();
    _ = s.step(0);
    _ = s.press(.enter);
    _ = s.step(0);
    try t.expectEqualDeep(ui.Rect{ .x = 16, .y = 4, .w = 14, .h = 4 }, route.screen.modalBounds().?);
    _ = s.press(.tab);
    _ = s.press(.enter);
    _ = s.step(0);
    try s.expectContains("3.1 mi");
    try t.expect(route.screen.focused() == .units);

    try s.clickId(&route.screen, .units);
    try s.resize(10, 6);
    _ = s.step(0);
    try t.expectEqualDeep(ui.Rect{ .x = 0, .y = 1, .w = 10, .h = 4 }, route.screen.modalBounds().?);
    try t.expect(route.screen.hit(1, 5) == null);
    s.click(1, 5);
    _ = s.step(0);
    try t.expect(!route.open and route.miles);
}
```

```sh
zig test -j1 --dep tidal -Mroot=units.zig -Mtidal=src/root.zig
zig run -j1 --dep tidal -Mroot=units.zig -Mtidal=src/root.zig
```

`.anchor.control` にはボタンの ID を指定します。フォームは同じフレームで計算したレイアウトから、ボタンの見えている範囲を探します。`.alignment = .end` はこの場合、右端を揃えます。30 列 × 9 行ならメニューの左上は (16, 4) です。10 列 × 6 行まで縮めると左上は (0, 1) になり、幅も 10 列に収まります。

- ポインターの位置が基準なら `.anchor = .{ .point = .{ .x = x, .y = y } }`、選択範囲なら `.area` を使えます。どちらも入れ子の深さにかかわらず、端末左上を (0, 0) とするセル座標です。
- `screen.modalBounds()` は枠を含む矩形を返します。`screen.hit(x, y)` はフォーカスを動かさず、ドラッグ中の入力先にも影響されず、その位置で操作できる部品を返します。
- メニューを開く、閉じる、中身を入れ替えるときは `screen.invalidate()` を返します。次の描画まで古い配置での入力を止められます。外側の左クリックで閉じる場合はボタンを離すところまで処理し、下の部品を誤って操作しません。
- 基準の部品が画面外に出たり無効になったり、表示する空間がなくなったりすると、メニューは見えなくなります。その間も背面には入力を渡しません。Esc で閉じられるようにし、項目を削除したときはメニューも閉じてください。狭い画面では `.border = false` にすると上下の枠に使う 2 行を操作に回せます。

## フォーカスを動かさずに補足を表示する

説明だけを添える場合は、レイアウトの計算時に `ui.layout.placePopup(bounds, anchor, options)` を呼びます。配置できる場合は結果の `.area` に表示領域、`.side` に表示方向が入ります。子キャンバスの `view` はローカル座標を受け取るので、描く前にキャンバスの原点を引いてください。この関数は配置だけを決めます。

| 設定 | 働き |
| --- | --- |
| `width`、`height` | 枠を含む希望の列数と行数。どちらかが 0 なら非表示です。 |
| `side` | 表示したい方向。既定は `.below` で、`.above`、`.right`、`.left` も選べます。 |
| `alignment` | 表示方向と直交する軸で先頭・中央・末尾を揃え、画面に収まる位置に寄せます。 |
| `gap` | 基準と表示領域の間に確保するセル数。既定は 0 です。 |
| `policy` | `.flip` は反対側も試し、`.around` はさらに残る 2 方向も試します。`.fixed` は指定した方向だけを使います。 |

表示できるセル数が最も多い候補を選び、同じなら先に試した方向を優先します。基準の見えている範囲には重ねません。たとえば (2, 3, 22, 10) の画面で (20, 11, 3, 1) の下に 9 列 × 4 行の表示を置こうとすると、上側の (15, 7, 9, 4) に収まります。括弧内は左から x、y、幅、高さです。

## ほかの言語から使う

[JavaScript と TypeScript](../bindings/js/README.md#attach-a-menu-to-a-control) には `modal({ anchor: "units", dismissOnOutsidePress: true, ... })` と `ui.placePopup` があります。[React](../bindings/react/README.md) と [Solid](../bindings/solid/README.md) のダイアログにも基準を指定できます。

独自のレイヤーを作る場合は、配置の計算とフォーカス管理を組み合わせます。[Rust](../bindings/rust/README.md#anchor-a-popup-to-a-button)、[Go](../bindings/go/README.md#anchor-a-popup)、[Python](../bindings/python/README.md#place-a-tooltip) の例もあります。[C](../include/tidal.h) では `tidal_place_popup` と `tidal_focus_hit` を使います。位置揃えのフィールド名は `align` です。配置する空間がない場合は 1 と空の領域が返ります。引数に誤りがあると 0 が返ります。
