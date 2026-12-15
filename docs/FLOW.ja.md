# 端末の幅に合わせてボタンを折り返す

[English](FLOW.md) · [ペインの配置](ARRANGE.ja.md) · [ラベルの省略](READABLE-LABELS.ja.md)

Zig の `V.flow` は、宣言順にボタンを並べ、幅が足りなくなるとボタンごと次の行に送ります。親の `V.column` が必要な高さを確保します。翻訳でラベルの長さが変わっても、折り返す幅を指定し直す必要はありません。

次の形式選択画面は、幅が30列ならボタンが1行に収まります。17列では1行目に Text と CSV、2行目に JSON と Markdown が並びます。Tab と Shift+Tab で行をまたいで移動できます。クリックまたは Enter で選択すると、端末を元に戻してから形式名を出力します。Esc で取り消せます。

リポジトリのルートに `format.zig` として保存し、`zig run --dep tidal -Mroot=format.zig -Mtidal=src/root.zig` を実行します。`run` を `test` に変えると、端末を開かずにサイズ変更とクリックをテストできます。

```zig
const std = @import("std");
const ui = @import("tidal");
const Format = enum { text, csv, json, markdown };
const V = ui.view.UI(Format);

const Chooser = struct {
    screen: V = .{},
    choice: ?Format = null,

    pub fn draw(self: *Chooser, c: ui.Canvas, _: ui.app.Frame) void {
        const buttons = V.flow(.{ .alignment = .center }, &.{
            V.button(.text, "Text"),
            V.button(.csv, "CSV"),
            V.button(.json, "JSON"),
            V.button(.markdown, "Markdown").shortcut('m'),
        });
        self.screen.draw(self, c, V.column(.{}, &.{
            V.text("Export as").accent().fixed(@intFromBool(c.h >= 3)),
            buttons,
        }));
    }

    pub fn event(self: *Chooser, ev: ui.input.Event) ui.app.Action {
        const result = self.screen.handle(self, ev);
        if (result.cancelled) return .quit;
        if (result.activated) |format| {
            self.choice = format;
            return .quit;
        }
        return result.action;
    }
};

pub fn main() !void {
    var model = Chooser{};
    try ui.run(std.heap.page_allocator, &model, .{
        .terminal = .{ .standalone = true, .mouse = true },
    });
    if (model.choice) |format| try std.io.getStdOut().writer().print("{s}\n", .{@tagName(format)});
}

test "Markdown follows the second line" {
    var model = Chooser{};
    var screen = try ui.testing.init(std.testing.allocator, &model, 30, 3, .{});
    defer screen.deinit();
    _ = screen.step(0);
    try std.testing.expect(model.screen.bounds(.markdown).?.y == 1);
    try screen.resize(17, 3);
    _ = screen.step(0);
    try std.testing.expect(model.screen.bounds(.markdown).?.y == 2);
    try screen.clickId(&model.screen, .markdown);
    try std.testing.expect(model.choice == .markdown);
}
```

## 幅、高さ、配置を決める

- **幅** ラベル、ボタン、チェックボックスは `.fit()` と同じく余白を含めて測ります。`V.button(.save, "保存")` は6セルです。その他の子要素は既定で1行を占めます。`.fixed(12)` で12セルを確保できます。設定済みの幅を上書きするには `.width(.{ .fixed = 12 })` を使います。行幅を超える要素は単独の行に置き、はみ出す部分を切り取ります。
- **割合** 行全体の幅を基準に小数点以下を切り捨てます。正の割合なら最低1セルです。`.gap = 0` にすれば `.percent(50)` の要素が2つ並びます。`.flex(1)` など正の重みを指定すると1行を占めます。行内で幅を分配するには `V.row` を入れます。
- **高さ** 既定は1行と上下の余白です。段落は折り返した行数を使います。行、列、パネルでは [`.fit()`](SCROLL-FORMS.md#fit-a-row-that-stacks) で割り当てられた幅に応じた高さを取れます。グループやリストに3行を確保するには `.height(.{ .fixed = 3 })` を指定します。直下の子要素に高さを明示する場合は固定値のみ有効です。他の指定では `tryDraw` が `error.InvalidControl` を返します。
- **間隔** 既定は要素間が1セル、行間が0行です。`.gap` と `.row_gap` で調整します。各行は上揃えで、一番高い要素に合わせます。高さが足りなければ先に行間を詰めます。列の中で高さを自動調整するフローは、同じ列の他の部品に必要な高さを確保してから行間を広げます。フローが複数ある場合は宣言順に行間を戻します。明示した固定の高さは変わりません。幅または高さが0の要素には間隔も付きません。
- **横位置** `.alignment` に `.left`（既定）、`.center`、`.right` を指定します。行ごとに揃えます。枠内の文字の位置は `.alignText()` で指定します。

折り返して位置が変わっても、フォーカスは同じ ID の要素に残ります。完全に隠れたボタンはクリックも Tab 移動もできず、ショートカット（上の例なら Alt+M）も無効になります。高さが足りなくても取り消せるようにしてください。長いフォームでは[スクロール可能な列](SCROLL-FORMS.md)に入れると、ボタン群全体が1つの子要素として動きます。

## 各言語で測定済みの要素を配置する

サイズが分かっているときは `flow` で描画とクリック判定に使う矩形を求めます。呼び出し自体は描画しません。直近の描画に使った矩形を元の ID と一緒に保持し、非表示の要素は判定から外します。サイズ変更時は再計算します。入力とフォーカスはアプリが管理します。Zig の `plan.hit(x, y)` は元のインデックスを返し、隙間など要素のない位置では `null` を返します。

同じ4つのボタンを座標 (2, 3) から配置します。行間を2行に指定しても、高さが3行なので実際の空きは1行です。[Python バインディング](../bindings/python/README.md)と同じ版のネイティブライブラリがあれば、端末を開かずに試せます。

```python
from tidal import Tidal, flow

labels = ["Text", "CSV", "JSON", "Markdown"]
with Tidal(19, 6) as ui:
    items = [(ui.measure(label) + 2, 1) for label in labels]
    plan = flow((2, 3, 17, 3), items, row_gap=2, align="center")
    assert (plan.height, plan.lines, plan.shown, plan.row_gap) == (3, 2, 4, 1)
    assert plan.rects[3] == (9, 5, 10, 1)
    for label, rect in zip(labels, plan.rects):
        if rect.width:
            ui.button(*rect, label)
    print(ui.snapshot())
```

幅を変えずに高さを2行にすると空きがなくなります。1行にすると JSON と Markdown の矩形はどちらも `(0, 0, 0, 0)` になります。先頭の2つのインデックスは変わりません。

### 言語別 API

| 言語 | 中央揃え、要素間1セル、希望する行間2行 | 要素 | 矩形 |
| --- | --- | --- | --- |
| Zig | `try ui.layout.flow(area, .{ .row_gap = 2, .alignment = .center }, &items)` | `ui.layout.FlowItem` | `plan.items()` |
| C / C++ | `tidal_flow(&area, 1, 2, TIDAL_CENTER, items, count, rects, &out)` | `tidal_flow_item` | `rects` |
| Rust | `flow(area, 1, 2, Align::Center, &items)?` | `FlowItem::new(w, h)` | `plan.rects` |
| Go | `ui.Flow(area, ui.FlowOptions{Gap: 1, RowGap: 2, Alignment: ui.AlignCenter}, items...)` | `ui.FlowItem{Width: w, Height: h}` | `plan.Rects` |
| Python | `flow(area, items, row_gap=2, align="center")` | `(w, h)` | `plan.rects` |
| JS / TS | `ui.flow(area, items, {rowGap: 2, align: "center"})` | `{width: w, height: h}` | `plan.rects` |

- 要素数は非表示のものも含めて **1〜64** 個です。座標は0始まりのセル単位で、`x + width` と `y + height` はそれぞれ8192以下です。サイズと間隔は非表示でも0〜8192の整数を指定します。空の領域では表示数0で成功します。引数が不正ならエラーです。[C](../include/tidal.h) では出力用に `count` 個の矩形と `tidal_flow_result` を用意します。成功時は1、不正な入力では両方の出力を変更せずに0を返します。
- 左揃え、中央揃え、右揃えが選べます。中央揃えで余りが奇数なら右側が1セル広くなります。Zig、Python、JS/TS の既定値は左揃え、要素間1セル、行間0行です。Go のゼロ値は要素間も0です。標準の間隔にするには `Gap: 1` を指定します。要素の高さは Zig と JS/TS では既定で1です。他の言語では明示してください。
- `rects[i]` は領域の原点を含む座標で、その領域内に収まる部分だけを返します。幅か高さが0なら間隔も省きます。非表示の矩形は全成分が0です。`shown` は表示要素数、`lines` は表示行数で、一部だけ見えるものも数えます。`height` は実際の均等な行間 `row_gap` を含みます。表示が2行未満なら行間は0です。JS/TS では `rowGap`、Go では `Height`、`Lines`、`Shown`、`RowGap` です。

高さの異なる要素、領域外の切り取り、不正なサイズについては[配置の実装](../src/layout_flow.zig)と[8クライアントの共通テスト](../tests/flow_parity.py)を参照してください。
