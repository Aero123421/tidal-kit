# 矢印キーでフォーカスを移す

[English](NAVIGATION.md) · [ダイアログの実装](../examples/projects.zig) · [言語間の比較テスト](../tests/navigation_parity.py)

`zig build projects` を実行します。プロジェクトを選んで **Enter**、続けて **→** で Cancel に移動します。もう一度 **→** を押しても Cancel に留まるので、**Enter** で変更せずに戻れます。Tab では先頭に戻ります。検索欄での左右キーは文字カーソルの移動に使えます。

矢印キーをどの場面で使うかはアプリ側で選べます。ダイアログのボタン、カードの一覧、ペインの移動などが適しています。エディターや候補一覧、スライダーでは各部品の操作を優先します。画面外の項目にも移れるよう、Tab と Shift+Tab は残しておきます。

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "arrow directions follow the layout after a resize" {
    const V = ui.view.UI(enum { apply, cancel });
    var screen = V{};
    var model = struct {}{};
    const buttons = V.row(.{ .gap = 1, .stack_below = 18 }, &.{
        V.button(.apply, "Apply").onRelease(),
        V.button(.cancel, "Cancel").onRelease(),
    });
    var grid = try ui.Grid.init(t.allocator, 24, 3);
    defer grid.deinit();
    const c = grid.canvas();
    screen.draw(&model, c, buttons);
    try t.expect(screen.neighbor(.right) == .cancel);
    try t.expect(screen.focused() == .apply);
    try t.expect(screen.moveFocus(.right));
    try t.expect(!screen.moveFocus(.right));

    screen.draw(&model, c.view(.{ .w = 12, .h = 3 }), buttons);
    try t.expect(screen.focused() == .cancel);
    try t.expect(screen.neighbor(.left) == null);
    try t.expect(screen.moveFocus(.up));
    try t.expect(screen.focused() == .apply);
}
```

## キーの処理

最後に描画した配置を使います。移動を許可する場面で修飾キーのない矢印を受け取ったら、移動用のメソッドを呼び、移動できた場合に再描画します。移動先の照会だけではフォーカス、貼り付け、ドラッグの状態は変わりません。矢印以外のキーには移動先がありません。

| 言語 | 右隣の ID を調べる | 移動する |
| --- | --- | --- |
| Zig | `screen.neighbor(.right)` | `screen.moveFocus(.right)` |
| C | `tidal_focus_neighbor(f, TIDAL_KEY_RIGHT)` | `tidal_focus_set(f, id)` |
| Rust | `focus.neighbor(Key::Right)` | `focus.move_focus(Key::Right)` |
| Go | `focus.Neighbor(ui.Right)` | `focus.MoveFocus(ui.Right)` |
| Python | `focus.neighbor("right")` | `focus.move_focus("right")` |
| JS / TS | `focus.neighbor("right")` | `focus.moveFocus("right")` |

C では照会結果が 0 以外なら、その ID を `tidal_focus_set` に渡します。Go は照会、移動ともに ID とエラーを返し、エラーなしの 0 は移動先がないことを表します。他の言語の移動メソッドは真偽値を返します。Zig では `ui.view.UI` と `ui.scene.Scene` の両方で使えます。`ui.scene.Press` を単独で使う場合は移動後に `sync` を呼んでください。

## 押したときとは別の画面で操作を確定させない

C・Rust・Go・Python では、同期した描画面のサイズ変更や破棄と同時に、古い当たり判定やキーによる確定が無効になります。サイズを元に戻しても再同期が必要です。現在と同じ寸法を指定しただけなら操作を継続できます。別の描画面に切り替えるときも、入力を振り分ける前に同期します。ボタンの ID と位置が同じでも、前の画面で押したボタンを新しい画面で離して確定することはできません。

同じ位置に別のファイルが表示されるなど、寸法が変わらずに対象だけが変わるときは明示的にルーターを無効化してから再描画・再同期します。JavaScript の実行ループにもリサイズの保護があります。Zig の通常の描画周期の外で画面を切り替える場合は `Scene.invalidate()` を呼びます。

## 移動先の決まり方

1. 現在の操作範囲でキーボード操作が有効な部品を、クリップ後の矩形で比較します。非表示や完全に覆われた部品は除きます。右に移動する場合、現在の右端より先から始まる部品が候補です。他の方向も同様です。
2. 左右なら同じ行にある部品、上下なら同じ列にある部品を優先します。1 行や 1 列でも共有すれば十分です。角だけが接する場合は斜めの候補になります。
3. 矩形どうしの最短距離が小さい順に選びます。同じ距離なら進行方向と直交する軸で中心のずれが小さい順、それも同じなら登録順です。

端では止まります。フォーカスが一時停止中、画面を無効化した直後、操作範囲が空の場合も移動しません。[リサイズ後は Tab で再選択できます](ACCESSIBILITY.md#follow-focus-without-a-mouse)。Zig の Scene で `.spatial = false` を指定すると Tab 順に残したまま、矢印による移動の起点と候補から外せます。View では画面外の部品や見出しが読めないボタンなどにこの設定を使います。

## 操作名が読めるときだけボタンを確定する

メニューで「削除」が隠れても、余白をクリックできる場合があります。全角文字の片側だけが欠ける場合もあります。取り消せない操作には、**確定した ID と、操作名がすべて見えていることの両方**を確認してください。[C のキューの例](../examples/queue.c)では Release と Hold にこの条件を使っています。

| 言語 | 操作名がすべて見えているかの判定 |
| --- | --- |
| Zig | `scene.buttonCaption(id, "削除") == .full` |
| C | `tidal_focus_button_caption(f, id, "削除", 6) == TIDAL_CAPTION_FULL` |
| Rust | `focus.button_caption(id, "削除") == Caption::Full` |
| Go | `caption, err := focus.ButtonCaption(id, "削除")` の後に `err == nil && caption == ui.CaptionFull` |
| Python | `focus.button_caption(id, "削除") == "full"` |
| JS・TS | 画面にあるボタンの ID で `focus.buttonCaption("delete") === "full"` |

`partial` は元の文字のうち空白以外の文字が 1 つ以上欠けずに見える状態、`hidden` はそれすら見えない状態です。余白や省略時に加えた「…」は含みません。重なる部品は無効なものも含めて描画順に登録し、描画時と同じ元の文字列を渡します。JavaScript はボタン自身から文字列を読み取ります。登録された位置や大きさを使う判定なので、後から直接描いた文字の重なりや、操作名の意味までは判断できません。

リサイズで押下中の操作は取り消されます。貼り付けの途中なら、次のイベントまでに同じ操作範囲の同じ入力欄に再同期できた場合に限り続きを受け取れます。入力先が変わったときは残りを破棄してください。
