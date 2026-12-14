# 入力欄に項目名と検証結果を添える

[English](FORM-ROWS.md) · [フォームとフォーカス](COMPONENTS.md) · [スクロール](SCROLL-FORMS.md) · [ワーカー](WORKERS.md)

プレースホルダーは入力すると消えます。どの項目に入力しているかを見失わないように、項目名を残し、あとから届く検証結果の場所も確保します。

| 表示領域 | 「名前」を検証中で、入力欄を 8 セル以上にしたい場合 |
| --- | --- |
| 15 × 2 | 項目名、`~`、入力欄が横並び。入力欄の下に「検証中」を表示。 |
| 14 × 3 | 上に「~ 名前」、中央に横幅いっぱいの入力欄、下に「検証中」を表示。 |
| 14 × 2 | 1 行目に「~ 名前  検証中」、2 行目に入力欄を表示。 |
| 14 × 1 | 項目名を省略し、記号と入力欄を優先。説明が隠れたことを返り値で通知。 |

```zig
const std = @import("std");
const ui = @import("tidal");
const V = ui.view.UI(enum { username, save });

test "a late availability check cannot approve a different name" {
    const t = std.testing;
    var grid = try ui.Grid.init(t.allocator, 24, 4);
    defer grid.deinit();
    var bytes: [64]u8 = undefined;
    var model = struct { username: ui.Field }{ .username = ui.Field.init(&bytes) };
    var screen = V{};
    const field = &model.username;
    try t.expect(field.set("ada"));

    // Take the token when sending a copy of the text to a worker.
    const pending = field.revision();
    var row = ui.form.Row{
        .label = "名前",
        .min_input = 8,
        .reserve_message = true,
        .status = .pending,
        .message = "検証中",
    };
    const input = V.field(.username, "");
    const narrow = grid.canvas().view(.{ .x = 1, .w = 14, .h = 4 });
    const layout = row.draw(narrow, .{});
    field.draw(narrow.view(layout.input), "", true, .{});
    try t.expect(layout.stacked and layout.height == 3);
    try t.expectEqual(1, grid.text_cursor.?.y);

    // The user edited the value before the worker replied.
    try t.expect(field.set("bob"));
    const approved = field.revision() == pending and field.submission() != null;
    try t.expect(!approved);
    row.message = "";
    row.status = .normal;
    try t.expectEqual(layout.input, row.layout(narrow.w, narrow.h).input);

    // Alternatively let a view own layout, focus and event routing.
    const form = V.column(.{}, &.{
        V.formRow(row, &input),
        V.button(.save, "Save").disabled(!approved),
    });
    screen.draw(&model, narrow, form);
    try t.expect(screen.focused() == .username and !screen.focus(.save));
    try t.expect(screen.bounds(.username).?.x == 1);
    screen.draw(&model, grid.canvas(), form);
    try t.expect(screen.bounds(.username).?.x == 7);
    try t.expectEqualStrings("bob", field.value());
}
```

## 入力欄の周囲を描く

`row.height(width)` は必要な高さを 1〜3 行で返します。描く前に各部の配置を知りたいときは `row.layout(width, available_height)` を使います。`row.draw(canvas, theme)` は入力欄の周囲を描き、同じ配置情報を返します。入力欄そのものと、その行全体の下に余った領域は呼び出し側が描きます。表示領域の幅や高さが 0 のときは入力先も空です。

各部の座標は**行の左上が原点**です。`canvas.view(layout.input)` に入力欄や横向きスライダーなど 1 行分の操作部品を描きます。C では `tidal_subrect(area, layout.input)` を描画とクリック判定の両方に使います。Zig の `V.formRow` には、描画が終わるまで有効な子部品のポインターを渡します。子部品の ID、ショートカット、入力処理をそのまま使えます。[スクロールする列](SCROLL-FORMS.md)に入れると、Tab で選んだ項目が見える位置に移動します。

- 複数の入力欄の左端をそろえるには、翻訳後の項目名のうち最も長いもののセル幅を、全行の `label_width` に指定します。間隔は 3 セルです。項目名、間隔、`min_input`（既定値 12）の合計幅を下回ると、高さに余裕がある場合は項目名が上に移ります。
- `message` にはその言語で短い 1 行の説明を入れます。`~` は確認中、`+` は有効、`!` はエラーを示します。エラーの記号にはモノクロでも分かる反転を使います。極端に狭い画面では入力欄が優先されます。`label_clipped` と `message_clipped` を確認し、長いエラーには詳細を読める画面も用意してください。
- `reserve_message` を有効にすると、状態が変わっても入力欄は動きません。状態表示は保存の可否を決めません。保存ボタンを有効にする時点と、実際に保存する時点の両方で入力値を検証します。

## 遅れて届く結果を扱う

UI スレッドで文字列をコピーし、レコードの ID と入力欄の版番号も一緒に渡します。UI の操作はそのスレッドに限り、返信時に ID と版が一致することを確認します。カーソル移動や範囲選択では版は変わりません。同じバイト数の文字列への置換でも版が進みます。貼り付けの途中や入力が拒否された直後は、**同じ版でも**確定できないため `submission()` などで確認してください。同じ版を複数回検証する場合はリクエスト番号も添えます。

| 言語 | 配置の計算 | 描画 | 版番号 |
| --- | --- | --- | --- |
| [Zig](../src/form.zig) | `row.layout` | `row.draw` · `V.formRow` | `field.revision()` |
| [C](../tests/interaction_parity/main.c) | `tidal_form_row(NULL, …)` | `tidal_form_row(ctx, …)` | `tidal_field_revision` |
| [Rust](../bindings/rust/README.md#align-labelled-inputs) | `layout_form_row` | `ui.form_row` | `field.revision()` |
| [Go](../bindings/go/README.md#align-labelled-inputs) | `tidal.MeasureFormRow` | `screen.FormRow` | `field.Revision()` |
| [Python](../bindings/python/README.md#align-labelled-inputs) | `measure_form_row` | `ui.form_row` | `field.revision` |
| [JS / TS](../bindings/js/README.md#align-labelled-inputs) | `ui.measureFormRow` | `ui.formRow` | `lineEditor.revision` |

[言語間の検証](../tests/interaction_parity.py)では、折り返しの境目で幅を 1 セル変え、実際の画面と端末へ送るバイト列を比較します。
