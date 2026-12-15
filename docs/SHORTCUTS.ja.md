# 表示中の画面に合わせてショートカットを切り替える

[English](SHORTCUTS.md) · [キーガイドとヘルプ](HINT_BARS.ja.md) · [画面のテスト](TEST-SCREEN.md) · [各言語の実装例](../tests/shortcuts_parity.py)

一覧で **Esc** を押すと終了します。ヘルプを開いているときは、同じキーでヘルプだけを閉じて一覧に戻りたいところです。画面やダイアログごとに、そこで使える操作の組（スコープ）を用意します。最下段の案内とキーの照合には同じ組を使い、返ってきた ID に応じてアプリが処理を実行します。

この API は v2.0.0 の配布後に追加されました。ソースとライブラリを同じチェックアウトで揃えてください。

## ボタンを押したまま画面を切り替える

マウスで **Quit** を押したまま **F1** でヘルプを開き、**Close** の上でボタンを離します。このとき、どちらの操作も実行されないことを確かめます。Zig ではモデルに `Bindings` を一つ保持します。`draw` の第 1 引数には操作対象の画面やレコードを識別する値を渡し、同じ対象を描き直す間はその値を保ちます。対象を切り替えたら、次の描画で ID が変わる場合もすぐに `invalidate()` を呼びます。描画を待つ間にキーが届いても、前の操作は実行されません。

リポジトリのルートで `shortcuts.zig` に保存し、Zig 0.14.1 で `zig test -j1 --dep tidal -Mroot=shortcuts.zig -Mtidal=src/root.zig` を実行します。

```zig
const std = @import("std");
const ui = @import("tidal");
const expect = std.testing.expect;
const Keys = ui.hints.Bindings(enum { quit, help, close });

test "Esc closes Help without quitting the list" {
    var grid = try ui.Grid.init(std.testing.allocator, 32, 1);
    defer grid.deinit();
    const row = grid.canvas();
    var keys = Keys{};
    const list = [_]Keys.Entry{
        .{ .id = .quit, .key = .{ .code = .escape }, .label = "Quit" },
        .{ .id = .help, .key = .{ .code = .f1 }, .label = "Help" },
        .{ .caption = "↑↓", .label = "Move" },
    };
    const help = [_]Keys.Entry{
        .{ .id = .close, .key = .{ .code = .escape }, .label = "Close" },
    };
    const esc = ui.input.Event{ .key = .{ .code = .escape } };
    const f1 = ui.input.Event{ .key = .{ .code = .f1 } };

    _ = try keys.draw(1, row, &list, .{});
    try expect(keys.matchUnhandled(esc) == .quit);
    const quit = keys.bar.bounds(.quit).?;
    const down = keys.bar.handle(.{ .mouse = .{
        .kind = .press,
        .button = .left,
        .x = quit.x,
        .y = quit.y,
    } });
    try expect(down.consumed and down.activated == null);

    _ = keys.bar.handle(f1);
    try expect(keys.matchUnhandled(f1) == .help);
    keys.invalidate();
    try expect(keys.matchUnhandled(esc) == null);

    _ = try keys.draw(2, row, &help, .{});
    const up = keys.bar.handle(.{ .mouse = .{
        .kind = .release,
        .button = .none,
        .x = quit.x,
        .y = quit.y,
    } });
    try expect(up.activated == null);
    try expect(keys.matchUnhandled(esc) == .close);

    keys.invalidate();
    _ = try keys.draw(1, row, &list, .{});
    try expect(keys.matchUnhandled(esc) == .quit);
}
```

テスト内の `matchUnhandled(esc)` は、その時点の割り当てを調べています。実際のイベントループではフォーカスの変化や貼り付けを含む**全イベント**を `keys.bar.handle` に渡します。`redraw` が立ったら再描画を依頼し、`activated` が返ったら一度だけ実行します。処理済みのイベントはそこで止めます。キーはフォーカスのある入力欄に先に渡し、欄が処理しなかったときだけ `keys.matchUnhandled(event)` で照合します。ダイアログを重ねたときは一番手前だけで入力を扱います。

## 案内を省いてもキーは使えるようにする

幅が 7 列になると **F1 Help** だけが残ります。保存の案内が消えても **Ctrl+s** は使えます。Delete は幅によらず無効です。矢印は一覧側が扱う移動操作の説明です。

`shortcuts.py` に保存します。`zig-out` にビルドした状態で、リポジトリのルートから `PYTHONPATH=bindings/python python3 shortcuts.py` を実行してください。

```python
from tidal import KeyEvent, Shortcut, Shortcuts, Tidal

save = KeyEvent("char", "s", ctrl=True)
keys = Shortcuts([
    Shortcut("save", save, "Save", pointer=False),
    Shortcut("help", KeyEvent("f1"), "Help", priority=2),
    Shortcut("delete", KeyEvent("delete"), "Delete", disabled=True),
    Shortcut(caption="↑↓", label="Move"),
])

with Tidal(40, 1) as ui:
    bar = keys.draw(ui, 0, 0, 40, 1)
    x, y, _, _ = bar.slots[1].key
    assert keys.action_at(bar.hit(x, y)) == "help"
    assert keys.action_at(0) is None
    assert keys.match_unhandled(KeyEvent("delete")) is None
    narrow = keys.draw(ui, 0, 0, 7, 1)
    assert narrow.shown == 1 and narrow.slots[0].bounds.width == 0
    assert keys.match_unhandled(save) == "save"
    assert keys.match_unhandled(KeyEvent("char", "S", ctrl=True)) is None
```

## キーやクリックから操作の ID を得る

各言語で同じ定義を使う場合は、1 スコープに 1〜64 項目を用意します。操作の項目ごとに、修飾キーを含めて一つのキーを指定します。無効な項目も含め、同じ組み合わせは重複して登録できません。案内だけの場合はキーや ID を省いて表示名を指定します。表示名には目に見える文字を含む UTF-8 の 1 行を使います。表示名を翻訳してもキーの割り当ては変わりません。

| 言語 | 定義と描画 | 未処理のキー | クリックが成立したとき |
| --- | --- | --- | --- |
| Zig | `ui.hints.Bindings(Id)`、`keys.draw(scope, row, &entries, options)` | `keys.matchUnhandled(event)` | `keys.bar.handle(event).activated` |
| Rust | `Shortcuts::new(&entries)?`、`hint_bar` に `&keys.hints()` と `disabled: keys.disabled()` を渡す | `keys.match_unhandled(event)` | `bar.hit(x, y)` が `Some(i)` なら `keys.action_at(i)` |
| Go | `NewShortcuts(entries)`、`keys.Draw(surface, area, opts)` | `keys.MatchUnhandled(event)` | `bar.Hit(x, y)` が成功したら `keys.ActionAt(i)` |
| Python | `Shortcuts(entries)`、`keys.draw(ui, x, y, w, h)` | `keys.match_unhandled(event)` | `keys.action_at(bar.hit(x, y))` |
| JavaScript / TypeScript | `ui.shortcuts(entries)`、`bar = keys.draw(ui, options)` | `keys.matchUnhandled(event)` | `bar.actionAt(bar.hit(x, y))` |
| C / C++ | `tidal_key_caption`、`tidal_caption_valid`、`tidal_hint_bar` | アプリでキーコード、文字、修飾キーを照合 | アプリで有効な項目の位置を判定 |

[C と C++](../include/tidal.h) では `tidal_key_caption` に 24 バイトのバッファーを渡します。戻り値は UTF-8 のバイト数で、末尾に NUL は付きません。無効なキーなら 0 が返り、容量不足の場合はバッファーが変更されません。返された長さを `tidal_hint.key_len` に使えます。

- **キーの照合**では、届いた値をそのまま使います。大文字の **Y** が Shift なしで届くことがあります。**Ctrl+s** と **Ctrl+S** は別の入力です。貼り付けた文字をキーイベントに変換せず、端末がフォーカスを失ったら照合を止めます。
- **クリック**は Zig のコントローラーを使う場合を除き、アプリ側で押下から解放まで追跡します。バーの左上を原点とし、押したときも離したときも同じスコープ、同じ配置で、同じ有効な項目に当たることを確認します。フォーカスを失ったとき、サイズやレコードが変わったときは押下を取り消します。項目の番号が同じでも操作対象は変わることがあります。
- **操作の有効・無効**は項目ごとに指定します。キー専用なら `pointer = false`、Rust は `.keyboard_only()`、Go は `KeyboardOnly: true` を使います。よく使う操作は優先度を上げ、短い説明も付けます。[ヘルプ](HINT_BARS.ja.md#省略した操作をヘルプで読めるようにする)には元の説明と無効な項目の番号を再利用できます。
