# 端末が狭くなっても本文を編集できるようにする

[English](ARRANGE.md) · [設定画面の実装](../examples/scroll_form.zig) · [ドラッグで分割](SPLIT.md) · [フォーカス移動](NAVIGATION.ja.md)

エディタには最低24列を確保し、残りにアウトライン、ファイル一覧の順に表示します。ファイル一覧は12列から16列まで広がります。描画とマウス処理で同じ矩形を使うので、幅ごとの分岐をそれぞれに書く必要はありません。

| 画面の列数 | ファイル一覧 | 本文 | アウトライン | 隣り合う領域の間隔 |
| ---: | ---: | ---: | ---: | ---: |
| 66 | 16 | 36 | 10 | 2 |
| 46 | 12 | 24 | 10 | 0 |
| 35 | — | 24 | 10 | 1 |
| 33 | — | 33 | — | 0 |
| 23 | — | — | — | 0 |

23列では `fits` が偽になります。全幅の簡易編集画面や、端末を広げる案内に切り替えられます。選択や取り消し履歴はモデルに残します。どの幅でも本文を出す場合は、本文の最小幅を小さくしてください。

`arrange` はセル単位の矩形を受け取り、同じ座標系の矩形を返します。描画は行いません。`canvas.view()` に渡すなら `canvas.bounds()` を使い、画面上のクリックと照合するなら画面を原点とした矩形を渡します。Zig のビューにも同じ指定を渡せます。

```zig
const std = @import("std");
const ui = @import("tidal");

test "the editor keeps its identity when the sidebar disappears" {
    const columns = [_]ui.layout.TrackSpec{
        .{ .min = 12, .max = 16, .priority = 1 },
        .{ .min = 24 },
        .{ .min = 10, .max = 10, .priority = 2 },
    };
    const plan = try ui.layout.arrange(.{ .w = 35, .h = 8 }, .horizontal, 2, &columns);
    try std.testing.expect(plan.fits);
    try std.testing.expectEqual(0, plan.rects[0].w);
    try std.testing.expectEqual(24, plan.rects[1].w);
    try std.testing.expectEqual(null, plan.hit(24, 0));
    try std.testing.expectEqual(2, plan.hit(25, 0));

    const V = ui.view.UI(enum { files, editor, outline });
    var view = V{};
    var grid = try ui.Grid.init(std.testing.allocator, 66, 8);
    defer grid.deinit();
    var model = struct { editor: ui.TextArea }{
        .editor = try ui.TextArea.init(std.testing.allocator, "Draft", 4096),
    };
    defer model.editor.deinit();
    try model.editor.setWrap(.word);
    const body = V.row(.{ .gap = 2, .tracks = &columns }, &.{
        V.button(.files, "Files"),
        V.textArea(.editor),
        V.button(.outline, "Outline"),
    });
    view.draw(&model, grid.canvas(), body);
    try std.testing.expect(view.focus(.editor));
    view.draw(&model, grid.canvas().view(.{ .w = 35, .h = 8 }), body);
    try std.testing.expect(view.focused() == .editor);
    try std.testing.expectEqual(plan.rects[1], view.bounds(.editor).?);
}
```

## どこから幅を譲るか

1. 優先度ゼロは必須です。すべての必須領域の最小幅を確保できなければ、何も配置しません。
2. 省略できる領域には1から255までの優先度を指定します。値が大きい順、同じなら定義順です。最小幅を確保できないものを飛ばし、次の候補を試します。画面上の並びは常に定義順です。
3. 残った幅の範囲で、指定値まで均等に間隔を広げます。非表示の項目には間隔を取りません。
4. 残りを重みで配り、各領域の上限で止めます。重みを「すでに追加した列数＋1」で割った値が最も大きい領域に次の1列を与えます。同点なら先に定義された領域を優先します。表示項目と間隔が同じなら、画面が広がったときに一部の領域だけ縮むことはありません。[実装](../src/arrange.zig)では確実に配れる分をまとめて計算します。

最小値と重みのゼロは1、最大値のゼロは上限なしを意味します。固定する場合は最小値と最大値に同じ正の値を指定します。項目は1〜64個、矩形の右端と下端は8,192以内、間隔と各寸法は8,192以下、重みは65,535以下です。

## 結果の読み方

- `rects[i]` の添字は表示・非表示を問わず変わりません。非表示の領域は4つの値がすべてゼロです。ここにはクリック先を登録しません。
- `fits` は必須領域が収まり、少なくとも1つ表示できたときに真になります。`shown` は表示数、`gap` は実際の間隔です。表示数が2未満なら間隔はゼロです。`spare` は配り終えた後に末尾に残ったセル数です。何も入らなければ軸の全長を返します。
- 指定の誤りはエラーです。空の画面や狭すぎる画面でも、指定が正しければ `fits` が偽の結果を返します。C では引数が不正な場合、どちらの出力も書き換えずにゼロを返します。

Zig の `V.row` と `V.column` は描画中だけ子の数と同じ長さの指定を借り、その軸の寸法を決めます。`stack_below` で横並びが縦に変わると、各要素の通常の高さ指定が使われます。`.fit()` を指定した列は、表示する項目の最小値と間隔の合計だけ高さを取ります。フォーカス中の操作が隠れるとフォーカスを保留し、直後の Enter で別のボタンを押すことを防ぎます。Tab で表示中の操作へ移動できます。

## 各言語からの呼び出し

| 言語 | 横に並べる場合 | 実例 |
| --- | --- | --- |
| Zig | `try ui.layout.arrange(area, .horizontal, 2, &tracks)` | [設定画面](../examples/scroll_form.zig) |
| Rust | `arrange(area, Axis::Columns, 2, &tracks)?` | [Rust](../bindings/rust/README.md) |
| Go | `tidal.Arrange(area, tidal.SplitColumns, 2, tracks...)` | [Go](../bindings/go/README.md) |
| Python | `arrange(area, "columns", 2, tracks)` | [Python](../bindings/python/README.md) |
| JS と TypeScript | `ui.arrange(area, "columns", 2, tracks)` | [JavaScript](../bindings/js/README.ja.md) |
| C | `tidal_arrange(&area, TIDAL_COLUMNS, 2, tracks, count, rects, &out)` | [C ヘッダー](../include/tidal.h) |

縦に並べると、最下行に操作を置いたり、[編集中の文章の高さ](TEXTAREA.md#grow-a-draft-as-you-type)に合わせて入力欄を広げたりできます。カードの一覧には[タイル](TILES.ja.md)、ボタンの折り返しには[フロー](FLOW.md)、ドラッグできる境界には[分割ペイン](SPLIT.md)が使えます。[比較テスト](../tests/arrange_parity.py)で8種類のクライアントの結果を照合します。

## 画面を縮めても編集中の項目を見失わないようにする

`zig build scroll-form` を実行し、**Tab** を 5 回押して **Space** で週次レポートを有効にします。44 列 × 5 行の[設定画面](../examples/scroll_form.zig)には最後の 3 項目が並び、左下に全 6 項目のうち 4〜6 番目を表示中と出ます。

```text
Notifications   Tab move   Space toggle
[x] Failed builds
[ ] New releases
[x] Weekly digest
4-6/6    Save  Ctrl+S        Cancel  Esc
```

16 列 × 4 行に縮めると、保存とキャンセルのキーが最上行に移ります。左下の総数を省くと、表示範囲と **Save** の間に 1 列の余白を残せます。項目名の末尾は省略しても、チェックの有無は先頭で読めます。

```text
Ctrl+S save  Esc
[ ] New releases
[x] Weekly dige…
5-6 Save  Cancel
```

24 列 × 1 行では `[x] Weekly digest` だけが残ります。**Ctrl+S** で設定を JSON として出力し、**Esc** で何も出力せず終了できます。フォームは項目の ID と設定値を保持し、編集中の項目が見えるようにスクロール位置を決めてから表示範囲を描きます。[リサイズ試験](VTERM.md)では各サイズの表示と、追加のキー操作なしで元の画面に戻ることを検証します。
