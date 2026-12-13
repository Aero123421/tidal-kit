# 一覧の一行に描く

[English](CANVAS.md) · [仮想リスト](JOBS.md) · [フォーカスと配色](ACCESSIBILITY.md) · [ブラウザで描く](../bindings/js/README.md)

ファイル名の右に更新日時を表示するなら、ファイル名を描く関数にはその欄の範囲だけを渡します。子の座標 (0, 0) はその範囲の左上です。子が 20 列を要求しても、親の右端まで 6 列しかなければ描けるのは 6 列です。

```zig
const std = @import("std");
const ui = @import("tidal");

test "select a result without hiding its neighbor" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 12, 4);
    defer grid.deinit();
    const screen = grid.canvas();
    const normal = ui.Style{ .fg = 0xcde0ee, .bg = 0x101820 };
    screen.clear(normal);
    _ = screen.text(8, 2, "NEXT", normal);

    const list = screen.view(.{ .x = 1, .y = 1, .w = 7, .h = 3 });
    const row = list.view(.{ .x = 1, .y = 1, .w = 20, .h = 1 });
    const used = row.text(0, 0, "A海e\u{301}B🌊", normal);
    row.restyle(.{ .bg = 0x407080, .opacity = 0.5, .add = .{ .underline = true } });

    try t.expectEqual(6, row.w);
    try t.expectEqual(5, used);
    try t.expect(row.get(1, 0).style.attrs.underline);
    try t.expect(screen.get(8, 2).cp == 'N');
    try t.expect(screen.get(8, 2).style.eql(normal));
}
```

`A海éB` は 5 列です。残る 1 列に波の絵文字は入らないので、直前で描画を止めます。文字の上だけをクリック可能にするには戻り値の幅を、一行全体を選択可能にするには切り詰めた後の行の幅を使います。フォーカス管理には画面全体の座標で登録します。

## 文字を残して強調する

先に一行を描き、検索で一致した範囲やマウスの下の項目、選択行の色と装飾を後から変えます。文字、表示幅、入力カーソルはそのままです。`海` の 2 列目から色を重ねるときは、`海` 全体の色が維持されます。画像の予約領域も変更しません。一方、既存の全角文字の半分に別の文字を書き込むと、境界の外にある残り半分も空白になります。毎回描画前に画面を消すか、一文字を複数の欄で共有しないようにします。

| 言語 | 子の領域を取得 | 色や装飾を変更 |
| --- | --- | --- |
| [Zig](../tests/interaction_parity/main.zig) | `parent.view(rect)` | `row.restyle(patch)` で全体を変更。部分的に変えるときはさらに子を作る |
| [C・C++](../tests/interaction_parity/main.c) | `tidal_subrect(parent, local)` または `tidal_inset(parent, dx, dy)` | `tidal_restyle(ctx, &row, fg, bg, opacity, add, remove)` |
| [Rust](../tests/interaction_parity/main.rs) | `parent.view(rect)` | `row.restyle(local, patch)?` |
| [Go](../tests/interaction_parity/main.go) | `row, err := parent.View(rect)` | `err = row.Restyle(local, patch)` |
| [Python](../tests/interaction_parity.py) | `parent.view(x, y, w, h)` | `row.restyle(x, y, w, h, bg=0x407080, opacity=128)` |
| [JS・TS](../tests/interaction_parity/main.mts) | `parent.region(rect)` | `row.restyle({ ...local, bg: 0x407080, opacity: 128 })` |

- C の戻り値は画面全体の座標です。`tidal_text_in` は子の中の座標で書けます。色を変えたくないときは `TIDAL_KEEP_COLOR` を渡します。
- 不透明度は色にだけ適用します。Zig は 0〜1、他言語は 0〜255 です。Go のゼロ値では色は変わりません。完全に置き換えるには `Opacity: 255` とします。装飾は解除してから追加します。
- 半透明の色は描画済みの色と混ざります。毎回下地から描き直すと、フレームごとに色が濃くなるのを防げます。下線や反転を併用すれば白黒でも区別できます。
- 状態は保持して、描画領域は描くたびに作り直します。リサイズやスクロール後も描画と当たり判定が揃います。幅か高さが 0 の領域も有効で、何も描きません。

[印刷待ち一覧](../examples/queue.c)は確認画面の背後を暗くする作例です。[言語間テスト](../tests/interaction_parity.py)では上記の各言語で同じ画面を描き、文字列と端末に送るバイト列を比較しています。
