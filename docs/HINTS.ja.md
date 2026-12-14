# 操作案内を一行に収める

[English](HINTS.md) · [キーガイドの設計](HINT_BARS.ja.md) · [ボタンの折り返し](FLOW.md) · [キー操作](ACCESSIBILITY.md) · [実際の使用例](../examples/ease_paint.zig)

分割した画面では、下端の案内に 10 列しか使えないことがあります。`Ctrl+` のように途中で切れると、何を押せばいいのか伝わりません。キーと操作名を一組にして、必要なら短い表示名を渡します。収まる項目だけが元の順序で表示されます。

| 列数 | 次の作例での表示 |
| --- | --- |
| 4 | `F2 ?` |
| 10 | ` F2 保存 ?` |
| 14 | `F2 保存 ? help` |
| 28 | `Ctrl+E export F2 保存 ? help` |

```zig
const std = @import("std");
const ui = @import("tidal");

test "keep the save key and its hit area together" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 12, 3);
    defer grid.deinit();
    const row = grid.canvas().view(.{ .x = 1, .y = 2, .w = 10, .h = 1 });
    const items = [_]ui.hints.Item{
        .{ .key = "Ctrl+E", .label = "export" },
        .{ .key = "F2", .label = "保存", .compact = "", .priority = 3 },
        .{ .key = "?", .label = "help", .compact = "", .priority = 2 },
    };
    const options = ui.hints.Options{ .gap = 1, .alignment = .right };
    const measured = try ui.hints.layout(row.w, &items, options);
    const bar = try ui.hints.draw(row, &items, options);
    try t.expectEqualDeep(measured.spans(), bar.spans());
    try t.expectEqual(2, bar.shown);
    try t.expect(bar.hit(0) == null);
    try t.expect(bar.hit(1) == 1);
    try t.expect(bar.hit(8) == null);
    try t.expect(bar.hit(9) == 2 and bar.spans()[2].compact);
}
```

## 残したい操作を決める

1. 優先度は 0〜255 で、大きいほど優先します。同じ値なら先に書いたものを優先します。長すぎるものは飛ばして次を試します。
2. `compact` を省くと操作名は常に全文です。`.compact = "CSS"` なら `Enter export CSS` を `Enter CSS` に短縮できます。キーだけで意味が通じる場合は `.compact = ""` とします。空文字列や空白だけのキーは非表示になり、他の項目の番号は変わりません。
3. まず許可された最短の表記で項目を選びます。余白があれば優先度順に操作名を元に戻します。最後に項目間の空きを 1 列から `gap` まで広げます。既定は 2 列です。

`ui.hints.Options.themed(theme)` でキーは太字、操作名は控えめな色になります。`key` と `label` に個別の色や装飾を指定することもできます。[描画領域](CANVAS.ja.md)の先頭行だけを書き換え、他の行には触れません。[複数選択](../src/multi_picker.zig)でチェック数と非表示件数を確保するように、常に表示したい状態は先に幅を取ります。

## クリックを扱う

キーへの応答や操作の許可はアプリ側で決めます。非表示項目の幅は 0 です。マウスの行と範囲を確認し、画面上の列から案内行の左端の列を引いて `hit` に渡します。押したときの操作 ID と範囲を記録し、押している項目の番号を `pressed` に渡します。同じ範囲の同じ操作で指を離したときだけ実行します。対象が動いたとき、フォーカスが外れたとき、別のキーが押されたとき、対象データが入れ替わったときは取り消します。`1–6 preset` のように複数の操作をまとめた案内は、キーボード専用にしても構いません。

1 行あたり 64 項目までです。ネイティブと Wasm の API は、キーと操作名の合計で UTF-8 の 1 MiB まで受け付けます。画面の幅は最大 8,192 列です。

| 言語 | 幅の計測 | 描画 |
| --- | --- | --- |
| [Zig](../src/hints.zig) | `ui.hints.layout` | `ui.hints.draw` |
| [C・C++](../tests/interaction_parity/main.c) | `tidal_hints` のコンテキストに NULL を渡す | `tidal_hints` に描画先を渡す |
| [Rust](../bindings/rust/README.md#fit-shortcuts-to-a-footer) | `layout_hints` | `ui.hints` |
| [Go](../bindings/go/README.md#fit-shortcuts-on-one-row) | `tidal.MeasureHints` | `screen.Hints` |
| [Python](../bindings/python/README.md#fit-keyboard-shortcuts-in-one-row) | `measure_hints` | `ui.hints` |
| [JS・TS](../bindings/js/README.ja.md) | `ui.measureHints` | `ui.hints` |

入力欄の横のヒントには、表示された範囲だけを[クリック専用の領域](ACCESSIBILITY.md#keep-typing-after-a-click)として登録できます。クリック後も同じ入力欄に打ち込めます。幅が狭くてヒントが隠れても、キーボードからは同じ操作を使えるようにしてください。

[言語間テスト](../tests/interaction_parity.py)では、同じ幅でボタンを押している間の項目番号と端末に送るバイト列を比較します。実際のクリック処理は [Easing](../examples/ease_model.zig) を参照してください。
