# ダイアログを閉じて、開いたボタンに戻る

[English](DIALOGS.md) · [通知設定を編集する](PREFERENCES.ja.md) · [キー操作](NAVIGATION.ja.md) · [ポップオーバー](POPOVERS.ja.md) · [サイズ変更中の入力](TERMINAL.md)

エディタで **Review** を開き、Tab で **Help** に移ってヘルプを開きます。最初の Esc で確認画面の **Help** に戻り、もう一度 Esc を押すとエディタの **Review** に戻るのが自然です。確認画面に戻るたびに先頭のボタンを選ぶと、次の Enter で意図しない処理を実行する可能性があります。

ボタンや入力欄の ID と、それらを載せるダイアログの ID を別々に持ちます。同じ内容を描き直す間は両方とも維持します。別のレコードを開いたら、ボタンの位置が同じでも新しいダイアログ ID を使います。

## 端末を使わずに試す

Zig 0.14.1 とソース版を使います。`drawDialogs` には、開いているダイアログを外側から順に渡します。テストではレイアウトのエラーを検出できる `tryDrawDialogs` を使います。

```zig
const std = @import("std");
const ui = @import("tidal");
const View = ui.view.UI(enum { edit, review, cancel, help, back });

test "Help returns to the control that opened it" {
    var grid = try ui.Grid.init(std.testing.allocator, 60, 18);
    defer grid.deinit();
    const c = grid.canvas();
    var model = struct {}{};
    var view = View{};
    const home = View.column(.{}, &.{
        View.button(.edit, "Edit"), View.button(.review, "Review"),
    });
    const dialogs = [_]View.Dialog{
        .{
            .scope_id = 7,
            .title = "Review changes",
            .body = View.row(.{}, &.{
                View.button(.cancel, "Cancel"), View.button(.help, "Help"),
            }),
        },
        .{
            .scope_id = 9,
            .title = "Help",
            .height = 5,
            .body = View.column(.{}, &.{
                View.text("Cancel keeps the draft."), View.button(.back, "Back"),
            }),
        },
    };
    try view.tryDrawDialogs(&model, c, home, &.{});
    try std.testing.expect(view.focus(.review));
    _ = view.invalidate();
    try view.tryDrawDialogs(&model, c, home, dialogs[0..1]);
    try std.testing.expect(view.focus(.help));

    _ = view.invalidate();
    const early = view.handle(&model, .{ .key = .{ .code = .enter } });
    try std.testing.expect(early.activated == null);
    try view.tryDrawDialogs(&model, c, home, &dialogs);
    try std.testing.expect(view.focused() == .back);
    try std.testing.expect(view.bounds(.cancel) == null);

    _ = view.invalidate();
    try view.tryDrawDialogs(&model, c, home, dialogs[0..1]);
    try std.testing.expect(view.focused() == .help);
    _ = view.invalidate();
    try view.tryDrawDialogs(&model, c, home, &.{});
    try std.testing.expect(view.focused() == .review);
}
```

アプリでは開いているダイアログの一覧を更新したら、イベントハンドラーから `view.invalidate()` を返します。再描画を要求し、まとめて届いた次の入力が古いボタンを押すのを防ぎます。`result.cancelled` なら一番手前の画面を閉じます。直近のレイアウトは `modalId()`、`modalDepth()`、`modalBounds()` で確認できます。表示領域が空のダイアログも、背後の画面への入力を止めます。

## 各言語の API

| 環境 | Review の上に Help を開く | Help を閉じる |
| --- | --- | --- |
| [Zig の型付きビュー](../src/view.zig) | `view.drawDialogs(&model, c, home, &dialogs)` | `dialogs[0..1]` を渡す |
| [Zig の Scene](../src/scene.zig) | `try scene.beginScopedFrame(&.{ 7, 9 })` | `&.{7}` を渡す |
| [C](../tests/native_focus.c)、[Zig 0.17](../bindings/zig17/README.md#restore-focus-after-a-nested-dialog) | `tidal_focus_sync_path` に ID 7、9 と深さ 2 を渡す | ID 7 と深さ 1 を渡す |
| [Rust](../bindings/rust/README.md#open-help-over-review) | `router.sync_path(&ui, &regions, &[7, 9])?` | `&[7]` を渡す |
| [Go](../bindings/go/README.md#open-help-over-review) | `router.SyncPath(screen, regions, []uint32{7, 9})` | `[]uint32{7}` を渡す |
| [Python](../bindings/python/README.md#restore-focus-through-nested-dialogs) | `focus.sync_path(ui, regions, [7, 9])` | `[7]` を渡す |
| [JS と TS](../bindings/js/README.ja.md#ヘルプを閉じて元のボタンに戻る)、React、Solid | Review の内側に Help を置き、それぞれの ID を保つ | Review を残して Help を取り除く |

ソース版の Zig の型付きビューとネイティブの API は最大 16 階層に対応します。ダイアログの ID は 0 以外で、開いている間は重複させません。従来の真偽値の API は ID 1 のダイアログを 1 枚扱います。新しい関数を使う場合は、ヘッダー、バインディング、ライブラリを同じ版に揃えてください。Zig の低レベルの Scene は呼び出し側で領域を用意します。`beginScopedFrame` の戻り値でダイアログの切り替わりを確認し、操作領域を登録して `endFrame` で確定します。

- **操作領域の登録**　部品の ID は画面全体で重複させません。ネイティブ版では一番手前の部品だけにモーダルのフラグを付けます。端末が狭くて部品を表示できないときも、開いているダイアログの ID はすべて渡します。JS で並列に置いたダイアログは独立しています。親に従って切り替わる画面は、親の内側に置くか親の ID をキーに含めます。
- **元の画面に戻るとき**　表示幅や高さが 0 になった部品は、再表示されるか利用者が移動するまでフォーカスを保留します。部品を取り除いたり無効にしたりすると、別の部品に移ることがあります。先頭には「キャンセル」などを配置し、確定前に対象のレコードと[ボタンの表示](NAVIGATION.ja.md)を確認してください。
- **入力の中断**　ダイアログが切り替わったら、ドラッグ中の仮表示を取り消します。手動で入力を振り分けている場合、貼り付け開始を受け取った部品にも中断を伝えます。[C のキュー](../examples/queue.c)に、貼り付けを途中で破棄する例があります。手前の画面が同じでも、親だけを差し替えたときにキー、マウス、貼り付けがどう扱われるかテストしてください。
