# スライダーで変更を試してから確定する

[English](SLIDER.md) · [動きの設計](MOTION.ja.md) · [実装](../src/slider.zig) · [テスト](../src/slider_test.zig)

不透明度や時間範囲を調整するとき、表示はポインターに合わせてすぐ更新したいものです。時間がかかる書き出し、設定ファイルへの保存、履歴の追加はボタンを離すまで待てます。スライダーに調整中の値を持たせ、確定時の処理を分けます。

| 結果 | アプリの処理 |
| --- | --- |
| `preview` | 現在値で再描画。操作範囲の外に出ても、移動とボタンを離すイベントを同じスライダーに渡します。 |
| `changed` | ボタンを離すか、ホイールやキーで調整した後に確定。保存済みの値と同じなら書き込みを省けます。 |
| `cancelled` | 値は操作前に戻っています。プレビューを描き直します。 |
| `ignored` | このコントロールへの対応は不要です。 |

## Zig のビューから使う

ビューが ID とモデルのフィールドを対応付け、フォーカス、ドラッグの追跡、取り消し、描画を管理します。途中の状態は `adjustment`、確定したコントロールの ID は `changed` で分かります。次の例をリポジトリ内で `opacity.zig` に保存し、`zig test --dep tidal -Mroot=opacity.zig -Mtidal=src/root.zig` で実行できます。

```zig
const ui = @import("tidal");
const t = @import("std").testing;

test "preview an opacity change and commit one value" {
    const V = ui.view.UI(enum { opacity });
    var view = V{};
    var model = struct { opacity: ui.Slider }{
        .opacity = try ui.Slider.init(100, 35, 10),
    };
    var grid = try ui.Grid.init(t.allocator, 32, 1);
    defer grid.deinit();
    try view.tryDraw(&model, grid.canvas(), V.slider(.opacity, .horizontal), null);

    var saved = model.opacity.value;
    const rail = view.bounds(.opacity).?;
    const press = view.handle(&model, .{ .mouse = .{
        .x = rail.x + rail.w - 1,
        .y = rail.y,
        .kind = .press,
        .button = .left,
    } });
    try t.expect(press.adjustment == .preview and press.changed == null);
    try t.expectEqual(100, model.opacity.value);
    const cancel = view.handle(&model, .{ .key = .{ .code = .escape } });
    try t.expect(cancel.adjustment == .cancelled);
    try t.expectEqual(saved, model.opacity.value);

    const edit = view.handle(&model, .{ .key = .{ .code = .page_up } });
    if (edit.changed == .opacity) saved = model.opacity.value;
    try t.expectEqual(45, saved);
}
```

引数は順に最大値、初期値、ページ幅です。0 と最大値の両端を含みます。50〜2,500 ミリ秒を表すなら、最大値を 2,450 にして読み出すときに 50 を足します。ページ幅を 0 にすると全体の 10 分の 1 を切り上げた値になります。割合は `slider.fraction()` で取得できます。

- 左と下で 1 減らし、右と上で 1 増やします。Shift と矢印キーの組み合わせ、Page Up、Page Down はページ単位です。Home と End で両端に移動します。
- 長さが 2 セル以上なら、つまみのセル内のどこを押しても、動かさずに離せば元の値を保ちます。ピクセル単位の入力に対応する端末では、押した位置を起点にするため、同じセル内の移動でも値を調整できます。長さが 1 セルのときはセル内の全ピクセルを使って値を選べます。ピクセル単位の入力がない場合はキーかホイールを使います。
- ドラッグ中の Esc はダイアログを閉じる前に値を元に戻します。フォーカスを失ったとき、スライダーの領域が変わったとき、ボタンが押されていない状態での移動を受け取ったときもドラッグを取り消します。隣に数値を描くときは配置が決まってから値を読みましょう。

## 独自の見た目にする

`ui.Slider` を単体で使うときは、ラベルやつまみを描く前に `sync(absolute_rect, axis)` に画面上の絶対座標を渡します。標準の `draw(canvas, axis, focused, theme)` も表示範囲に合わせて位置と大きさを更新します。どちらも `cancelled` を返す場合があります。キーはフォーカス中のコントロールだけに渡し、左ボタンを押した後は `dragging()` が真の間、移動やボタンを離すイベントを渡し続けます。フォーカス変更も渡し、コントロールを取り除く前やダイアログで隠す前に `cancel()` を呼びます。

標準のつまみと位置を合わせるには `slider.thumbCell()` を使います。同期した領域の左端を 0 とする列番号か、上端を 0 とする行番号を返します。領域が空または無効な場合は `null` です。ちょうど 2 セルの中間なら最大値の側に丸め、その後で縦方向の位置を反転します。例えば縦 4 行の中央の値は行番号 1 に表示されます。

曲線の制御点など 2 次元の入力には [PaneMap](VIEWPORT.ja.md) を使うと、ポインターの位置を絵の座標に変換できます。[曲線エディター](../examples/ease_model.zig) は操作開始時の制御点とポインターの位置を記録し、キャンセル時に元の値を復元します。

| 言語 | 使い始めるには |
| --- | --- |
| [C](../include/tidal.h) | `tidal_slider` と `tidal_slider_event` |
| [Rust](../bindings/rust/README.md#adjust-a-value-with-a-slider) | `Slider::new(100, 35)?` |
| [Go](../bindings/go/README.md#add-a-slider) | `tidal.NewSlider(100, 35)` |
| [Python](../bindings/python/README.md#preview-and-commit-a-slider) | `Slider(100, 35, page=10)` |
| [JavaScript と TypeScript](../bindings/js/README.ja.md) | `ui.slider(100, 35)` と `view(gain, { id: "gain", height: 1 })` |
