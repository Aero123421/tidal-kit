# Zig の画面で配色と余白を共有する

[English](DESIGN.md) · [Files](FILES.ja.md) · [型付きビュー](COMPONENTS.md) · [Canvas](CANVAS.ja.md)

ファイル一覧からプレビューへフォーカスを移しても、どのファイルを読んでいるかは一覧に残したいところです。選択した行の背景を保ち、フォーカスの印だけを操作中の領域に移します。アプリで選択とフォーカスを別々に管理し、一覧の描画処理とプレビューの部品には同じ `ui.design.System` を渡します。

このリポジトリと Zig 0.14.1 を使います。ここで扱うシステム、型付きビューの拡張、一覧とプレビューの部品は v2.0.0 のリリース後に Zig ソース版へ追加されました。7 言語で共通の配色については[パレット](PALETTE.ja.md)を参照してください。

## 端末を開かずに描画を試す

以下をリポジトリ直下の `design_test.zig` に保存します。配色を Paper に切り替え、見出しの色を保ったまま斜体を加えます。描画後のセルのスタイルと、画面幅が 80 列を下回ったときの配置をテストします。

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { open });

test "a list and a typed preview share one design system" {
    const system = ui.design.System{
        .theme = ui.design.preset(.paper),
        .styles = .{ .title = .{ .add = .{ .italic = true } } },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 96, 3);
    defer grid.deinit();
    const c = grid.canvas();
    c.clear(system.style(.body, .{}));

    const panes = ui.workspace.split(c, system, .{});
    const label = ui.workspace.row(panes.list.view(.{ .w = panes.list.w, .h = 1 }), system, .{
        .label = "notes.md",
        .meta = "421 B",
        .state = .{ .selected = true },
    });

    const name = c.get(label.x, label.y);
    try std.testing.expect(name.cp == 'n' and name.style.attrs.underline);

    const preview = panes.detail orelse return error.MissingPreview;
    var screen = V{ .system = &system };
    var model = struct {}{};
    screen.draw(&model, preview, V.column(.{}, &.{
        V.text("Notes").semantic(.title),
        V.button(.open, "Open"),
    }));
    try std.testing.expect(preview.get(0, 0).style.eql(system.style(.title, .{})));
    const narrow = c.view(.{ .w = 79, .h = c.h });
    try std.testing.expect(ui.workspace.split(narrow, system, .{}).detail == null);
}
```

```sh
zig test --dep tidal -Mroot=design_test.zig -Mtidal=src/root.zig
```

## 必要な部分だけ変える

- **配色**　`System{}` の初期配色は Harbor です。アプリの配色を引き継ぐには、既存の `ui.widgets.Theme` を `.theme` に指定します。システムを指定しないビューは従来のテーマを使います。
- **状態**　独自に描画するときは `system.style(part, state)` を呼びます。行の背景には `.row`、名前には `.body`、付随する情報には `.secondary` を使います。3 か所に同じ選択状態を渡すと、右端まで背景が揃います。フォーカスの印には `.marker` を使います。カスタムビューで部位ごとのスタイルが必要なら、コンテキストにシステムを持たせます。
- **上書き**　`.styles.title` などの指定は、状態に応じたスタイルを決めた後で適用します。指定した色や属性だけが変わり、属性は削除してから追加します。背景色を固定すると選択が見えなくなることがあるので、フォーカスを移した後も選択行を判別できるか確認します。
- **適用範囲**　ビュー全体には `screen.system = &system` を指定します。あるノードとその子孫に限る場合は、そのノードに `.withSystem(&system)` を付けます。参照先は描画が終わるまで有効にしてください。`.themed(theme)` でその部分だけ従来のテーマに戻せます。同じノードで両方を指定すると後の指定が優先されます。ラベルや段落に `.semantic(.warning)` を付けて警告を強調するときは、理由も文中に書きます。

| 型付きビュー | [`system.styles`](../src/system.zig) で変更する部位 |
| --- | --- |
| テキストと段落 | 通常は `.body`、補足は `.secondary`、強調は `.accent`。`.semantic()` で部位を指定可能 |
| ボタンとチェックボックス | `.button` |
| タブ | `.tab` |
| 一覧 | 背景は `.row`、ラベルは `.body`、フォーカスの印は `.marker` |
| 入力欄とテキストエリア | エディタの描画後に `.field` でセルを調整 |
| 操作案内 | キーと説明の書式はバーのオプションで指定し、最後に `.footer` をバー全体に適用 |

## 画面幅に合わせる

左右の余白とペイン間の間隔は、標準の `.regular` で 1 セルと 2 セル、`.compact` で 0 と 1、`.spacious` で 2 と 3 です。`.inset_cells` と `.gap_cells` で個別に変更できます。型付きビューの配置には `.padding(system.inset(c.w), 0)` と `.gap = system.gap(c.w)` を明示します。描画先の幅を渡すと、狭いペインでも余白を縮められます。

`ui.workspace.split` は既定で幅の 40% を一覧に割り当て、30〜52 列に収めます。データに合わせて `.percent`、`.minimum`、`.maximum`、`.breakpoint` を調整できます。既定では 80 列未満で一覧だけを表示し、`.detail_only = true` でプレビューに切り替えます。プレビューだけを表示するときは一覧の幅が 0 になります。選択とスクロール位置は切り替え後もモデルに残します。

`ui.workspace.heading` には高さ 1 行の描画領域を渡し、パス、名前、件数を `.context`、`.title`、`.meta` に指定します。一覧は見えているレコードごとに `ui.workspace.row` で描きます。名前の強調には `.strong = true` を使います。戻り値はラベル欄の矩形で、座標はグリッド左上が基準です。名前だけを独自に描き直すときに使えます。行全体をクリック対象にする場合は、ペインの範囲と表示中の先頭行の位置で判定します。[Files の実装](../examples/files.zig)で一連の処理を確認できます。

長い日本語のファイル名を選び、幅を 80 → 79 → 80 列と変えてみてください。選択が残るか、前のプレビューが消えるか、クリックした行と対象が一致するかを確認します。[モノクロ表示](ACCESSIBILITY.md)でもキーボードのフォーカスを見分けられるか試します。
