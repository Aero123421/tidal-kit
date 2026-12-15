# 画面の配色と余白を共有する

[English](DESIGN.md) · [Files](FILES.ja.md) · [型付きビュー](COMPONENTS.md) · [Canvas](CANVAS.ja.md)

ファイル一覧からプレビューへフォーカスを移しても、どのファイルを読んでいるかは一覧に残したいところです。選択した行の背景を保ち、フォーカスの印だけを操作中の領域に移します。アプリで選択とフォーカスを別々に管理し、一覧の描画処理とプレビューの部品には同じ `ui.design.System` を渡します。

以下の配置とスタイルは、どの言語からも共通の Zig 実装を呼び出します。v2.0.0 より後に追加した機能なので、同じソースからビルドしたヘッダー、ライブラリ、バインディングを組み合わせます。Zig の作例は 0.14.1 用です。基本の 6 色は[パレット](PALETTE.ja.md)で選べます。

## 開発言語を選ぶ

| 作例 | 設定 | 領域を分割 | 1 行の計測と描画 |
| --- | --- | --- | --- |
| [Zig 0.14.1](../tests/workspace_parity/main.zig) | `ui.design.System` | `ui.workspace.layout` | `measureRow`, `paintRow` |
| [C](C.ja.md#一覧とプレビューを画面幅に合わせる) | `tidal_system` | `tidal_workspace_split` | `tidal_workspace_row` |
| [Rust](RUST.md#画面が狭くても再試行と終了を残す) | `DesignSystem` | `system.split` | `system.measure_row`, `ui.workspace_row` |
| [Go](GO.md#画面が狭くても再試行と終了を残す) | `DesignSystem` | `system.Split` | `system.MeasureRow`, `s.WorkspaceRow` |
| [Python](PYTHON.md#一覧と詳細を画面幅に合わせて切り替える) | `DesignSystem` | `system.split` | `system.measure_row`, `ui.workspace_row` |
| [JS・TS](../bindings/js/README.ja.md#一覧と詳細を画面幅に合わせる) | `ui.designSystem()` | `system.split` | `system.measureRow`, `ui.workspaceRow` |

Zig で分割後の領域に直接描くには、描画範囲を限定したキャンバスを返す `ui.workspace.split` が便利です。C では行の計測時にコンテキストを NULL にします。[Zig 0.17 版の Jobs](../bindings/zig17/README.md#show-a-preview-when-the-terminal-is-wide-enough) でもこの C API を使用しています。[言語間の比較テスト](../tests/workspace_parity.py)ではセル座標、ヘルプの折り返し、指定した不透明度で色を重ねた見出しを含む SVG が一致することを確認しています。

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

test "measure an absolute row before choosing the detail view" {
    const system = ui.design.System{};
    const area = ui.Rect{ .x = 3, .y = 2, .w = 80, .h = 8 };
    const panes = ui.workspace.layout(area, system, .{});
    try std.testing.expectEqual(32, panes.list.w);
    try std.testing.expectEqual(37, panes.detail.?.x);
    const item = ui.workspace.Row{ .label = "東京の議事録.md", .meta = "421 B" };
    const row = ui.workspace.measureRow(panes.list, system, item);
    try std.testing.expectEqual(4, row.label.x);
    try std.testing.expectEqual(2, row.label.y);
    try std.testing.expectEqual(5, row.meta.w);
    try std.testing.expect(!row.clipped);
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

### タイトルと本文に同じ設定を使う

先ほどの `design_test.zig` に追加します。タイトルの入力欄には画面全体を渡していますが、描画するのは先頭行だけです。下の本文を無効状態で描画した後も、日本語入力の候補位置はタイトルの「東京」の直後に残ります。

```zig
test "title and draft keep a single input cursor" {
    const system = ui.design.System{
        .theme = ui.design.preset(.paper),
        .styles = .{ .field = .{ .add = .{ .underline = true } } },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 24, 6);
    defer grid.deinit();
    var bytes: [64]u8 = undefined;
    var title = ui.Field.init(&bytes);
    try std.testing.expect(title.set("東京"));
    var draft = try ui.TextArea.init(std.testing.allocator, "Platform 4", 512);
    defer draft.deinit();

    const c = grid.canvas();
    title.drawStyled(c, "Station", &system, .{ .focused = true });
    const cursor = grid.text_cursor.?;
    try std.testing.expectEqual(4, cursor.x);
    try std.testing.expect(!c.get(0, 1).style.attrs.underline);

    const body = c.view(.{ .y = 1, .w = c.w, .h = c.h - 1 });
    draft.drawStyled(body, &system, .{ .disabled = true });
    try std.testing.expect(c.get(0, 1).style.attrs.underline);
    try std.testing.expectEqual(cursor, grid.text_cursor.?);
}
```

無効状態はフォーカス指定より優先され、途中の貼り付けを中断します。無効中の部品へのイベント送信はアプリ側で止めます。エディタが選択範囲・カーソル・プレースホルダを描き、その上に無効状態の装飾、最後に `.field` の指定を適用します。テーマの選択色を使う場合は背景色を上書きせず、下線など必要な箇所だけ指定します。

[C](C.ja.md#保存ボタンと入力欄をつなぐ)、[Rust](../bindings/rust/README.md#share-a-style-across-editors)、[Go](../bindings/go/README.md#share-a-style-across-editors)、[Python](../bindings/python/README.md#share-a-picker-style-with-a-panel)、[JS と TS](../bindings/js/README.md#share-a-design-system-across-editors) でも同じ順序です。[エディタの比較テスト](../tests/editor_parity.py)では半透明の背景を指定し、無効化してからフォーカスを戻したときの ANSI 出力を比較します。この設定には同じソース版からビルドした SDK を使ってください。従来のテーマ指定は同じ配色で使えます。

### 保存中も今の値を見せる

保存中だけ操作を無効にしても、選択中のタブやリストの項目には、単色表示でも下線が残ります。フォーカスは次に操作できる部品へ移ります。自前の描画でも `.selected` と `.disabled` を両方渡してください。別の印で選択を示せる場合は `.styles.tab.remove.underline` で下線を外せます。

**請求書作成**、**請求書履歴**、**設定** の 3 件を `V.tabs` に渡すと、24 列では 12 列ずつ 2 件を表示します。右へ移動すると 3 件目が現れます。33 列なら各項目に 1 列以上の余白を残して全件を表示できます。クリック判定にも同じ範囲を使います。[レイアウトの記録](LAYOUT-INSPECTION.ja.md#選択中のタブや行の文字幅を調べる)で、選択中の項目と名前に使える列数を調べられます。

## 画面幅に合わせる

左右の余白とペイン間の間隔は、標準の `.regular` で 1 セルと 2 セル、`.compact` で 0 と 1、`.spacious` で 2 と 3 です。`.inset_cells` と `.gap_cells` で個別に変更できます。型付きビューの配置には `.padding(system.inset(c.w), 0)` と `.gap = system.gap(c.w)` を明示します。描画先の幅を渡すと、狭いペインでも余白を縮められます。

`ui.workspace.split` は既定で幅の 40% を一覧に割り当て、30〜52 列に収めます。データに合わせて `.percent`、`.minimum`、`.maximum`、`.breakpoint` を調整できます。既定では 80 列未満で一覧だけを表示し、`.detail_only = true` でプレビューに切り替えます。プレビューだけを表示するときは一覧の幅が 0 になります。選択とスクロール位置は切り替え後もモデルに残します。

`ui.workspace.heading` には高さ 1 行の描画領域を渡し、パス、名前、件数を `.context`、`.title`、`.meta` に指定します。一覧は見えているレコードごとに `ui.workspace.row` で描きます。名前の強調には `.strong = true` を使います。戻り値はラベル欄の矩形で、座標はグリッド左上が基準です。名前だけを独自に描き直すときに使えます。行全体をクリック対象にする場合は、ペインの範囲と表示中の先頭行の位置で判定します。[Files の実装](../examples/files.zig)で一連の処理を確認できます。

長い日本語のファイル名を選び、幅を 80 → 79 → 80 列と変えてみてください。選択が残るか、前のプレビューが消えるか、クリックした行と対象が一致するかを確認します。[モノクロ表示](ACCESSIBILITY.md)でもキーボードのフォーカスを見分けられるか試します。

## ステータス行の語句を途中で切らずに表示する

[Logs のサンプル](LOGS.ja.md)で **Ctrl+F**、**S19**、**Enter** の順に入力します。高さを 12 行にして幅を 36 列から 20 列に縮めてください。[ステータス行](../examples/log_paint.zig)は左右に 1 セルずつ余白を取り、今のエラーが何件目かを右端に残します。

```text
 4 errors  6 warnings  Error 1 of 4
 4 errors W 6 E 1/4
```

次のテストを `design_test.zig` に追加します。描画時に余白は付かないので、余白を除いた内側の領域を渡します。書き換わるのはその先頭行だけです。

```zig
test "keep the current error at the right edge" {
    const ws = ui.workspace;
    const facts = [_]ws.Fact{
        .{ .text = "4 errors", .short = "E 4", .part = .danger, .priority = 2 },
        .{ .text = "6 warnings", .short = "W 6", .part = .warning, .priority = 1 },
        .{ .text = "Error 1 of 4", .short = "E 1/4", .trailing = true, .priority = 3 },
    };
    var grid = try ui.Grid.init(std.testing.allocator, 36, 1);
    defer grid.deinit();
    for ([_]usize{ 20, 36 }) |width| {
        const area = ui.Rect{ .x = 1, .w = width - 2, .h = 1 };
        const plan = try ws.measureStatus(area, .{}, &facts);
        const line = try ws.paintStatus(grid.canvas().view(area), .{}, &facts);
        try std.testing.expectEqualSlices(ws.StatusSlot, plan.placements(), line.placements());
        const position = line.slots[2];
        try std.testing.expect(if (width == 20) position.form == .short else position.form == .full);
        try std.testing.expectEqual(width - 1, position.bounds.x + position.bounds.w);
    }
}
```

- **幅に収める。** 優先度（0〜255）が高い順に、同じなら入力順に、短い方の表記を 1 セル以上空けて配置します。余裕があれば優先順に通常表記に戻し、次に予約幅（`reserve_cells`、0〜8192）をすべて確保できる場合だけ適用し、最後に間隔を設定値まで広げます。
- **位置を確認する。** `trailing` で右寄せにします。左右それぞれで入力順を保ち、結果も入力順に返ります。`bounds` は文字部分だけの絶対セル座標です。収まらない項目は `.hidden` になり、座標と大きさはすべて 0 です。
- **入力を確認する。** 最大 64 項目、短縮形を含めて合計 1 MiB までの単一行 UTF-8 文字列を使います。各表記には見える文字が必要です。短縮形が不要なら `short` を省きます。入力に誤りがあれば画面は変わりません。

| 作例 | 計測 | 描画 |
| --- | --- | --- |
| [Zig](../tests/workspace_parity/main.zig) | `ui.workspace.measureStatus` | `ui.workspace.paintStatus` |
| [C / C++](../tests/workspace_parity/main.c) | `tidal_workspace_status(NULL, …)` | `tidal_workspace_status(ctx, …)` |
| [Rust](../tests/workspace_parity/main.rs), [Python](../tests/workspace_parity.py) | `system.measure_status` | `ui.workspace_status` |
| [Go](../tests/workspace_parity/main.go) | `system.MeasureStatus` | `ui.WorkspaceStatus` |
| [JavaScript / TypeScript](../tests/workspace_parity/main.mts) | `system.measureStatus` | `ui.workspaceStatus` |

## フォーカスと選択を見分ける

80 桁の既定の配置では、一覧が 32 桁、間隔が 2 桁で、詳細欄に 46 桁を使えます。上のテストでは左端の座標が 3 なので、詳細欄の開始位置は 37 です。計測結果は絶対座標です。部分キャンバスに描く際は、その領域の左上を原点とします。`ui.workspace.paintRow` は `measureRow` と同じく、ラベルと補足欄の矩形、ラベルの全幅、省略の有無を返します。`ui.workspace.row` の戻り値はラベルの矩形だけです。

左右に余白がある場合は、左端の印がキーボードの操作先を示します。余白がない場合は操作中のラベルを反転し、検索に一致した箇所に下線を付けます。詳細欄へ移動しても一覧の選択は残ります。行全体が一致する場合も、下線の変化で操作先を見分けられます。明示したスタイルの指定は最後に適用します。

[画面下の操作バー](HINT_BARS.ja.md)と説明の一覧には同じ操作定義を使えます。[Preferences](PREFERENCES.ja.md) では、使えないキーを暗くしても理由が読み取れるようにしています。
