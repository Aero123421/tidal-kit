# どこで文字が見切れたかを調べる

[English](LAYOUT-INSPECTION.md) · [Files](FILES.ja.md) · [Zig API](../src/inspection.zig) · [JavaScript のテスト](../bindings/js/recorder.test.js)

狭い一覧でファイル名の一部が読めなくなったとき、ウィンドウを広げる必要があるでしょうか。サイズ表示を外して数列戻せば足りるかもしれません。現象が起きた幅で画面を固定すると、端末を広げても元の配置を保ったまま調べられます。

この機能は v2.0.0 の公開後に追加されました。Zig 0.14.1 でこのリポジトリのルートから試せます。1 行目は対話操作、2 行目は 1 画面分のテキスト出力です。

```sh
zig build files -- --inspect-layout 38 14 --filter target reports
zig build files -- --snapshot 96 19 --inspect-layout 38 14 --filter target reports
```

![Kitty で 38 列 14 行の Files を固定した状態。31 セル必要なファイル名に 27 セルを割り当てている。一覧がクリックとキー入力の両方を受け取る。](layout-viewer.png)

この[撮影例](TERMINAL-CAPTURES.md)では絞り込みを解除して同じファイルを選んでいます。一覧の 38 列のうち、余白とサイズ表示に 11 列使っています。**Text clipped** の行を見ると、あと 4 セルあれば名前を全部表示できると分かります。**Pointer** はクリックを受け取る箇所、**Focus** は次のキー入力を受け取る箇所です。上のコマンドで絞り込むと、クリック先は一覧のまま、入力先だけが検索欄に移ります。

## 固定した画面を調べる

| 操作 | 動作 |
| --- | --- |
| 矢印、クリック、Page Up / Down | 元の画面内で文字を選択。全角文字も 1 文字ずつ移動。座標は 0 始まり |
| `]` / `[` | 次または前の、表示が切れた項目に移動 |
| `p` | 選択中の要素の親を調べる |
| Tab | 元の画面と詳細一覧を切り替える。詳細は上下キーでスクロール |
| Esc | 詳細から元の画面へ戻り、もう一度押すと検査を終了 |
| Files の F12 | アプリに戻る。アプリではその時の選択状態を指定サイズで再度固定する。`--inspect-layout` 指定時のみ有効 |

固定した画面で **Choose** をクリックしても、該当セルの情報が表示されるだけです。ファイルを選ぶにはアプリに戻ります。画面のコピーにはパスや入力途中の文字が含まれます。調査後は閉じ、画面を共有する前には内容を確認してください。

## 端末を開かずに配置をテストする

Zig の型付きビューに記録先を渡すと、普段の描画時に配置を取得できます。次の例では「青い山」の 3 文字で 6 セルを使い、末尾の「!」が入りません。内側に配置したペインで、次の行のボタンがクリックできることも確かめます。

```zig
const std = @import("std");
const ui = @import("tidal");

test "a narrow pane still has a usable Save button" {
    const a = std.testing.allocator;
    var grid = try ui.Grid.init(a, 24, 6);
    defer grid.deinit();
    const pane = grid.canvas().view(.{ .x = 2, .y = 1, .w = 6, .h = 2 });

    const V = ui.view.UI(enum { save });
    var recorder = ui.inspection.Recorder(8){};
    const sink = recorder.sink();
    var view = V{ .inspector = sink };
    var model = struct {}{};
    try view.tryDraw(&model, pane, V.column(.{}, &.{
        V.text("青い山!"),
        V.button(.save, "Save"),
    }), null);

    try std.testing.expect(sink.stats.omitted == 0);
    const label = sink.records()[1];
    try std.testing.expect(label.text_cells == 7 and label.reason == .text);
    const save = sink.find("save") orelse return error.MissingControl;
    try std.testing.expect(sink.hit(3, 2) == save);

    var frozen = try ui.inspection.Viewer.capture(a, pane, sink);
    defer frozen.deinit();
    frozen.select(save);
    frozen.draw(grid.canvas());
    try std.testing.expect(frozen.selection().?.focused);
}
```

- 記録先を接続している間は、メモリ上でレコーダーを移動しないでください。再描画や無効化で記録は置き換わります。`Recorder(8)` はコンテナを含む 8 要素分の領域を確保します。大きな画面では `Sink.init(storage)` でバッファを渡せます。要素が見つからない場合は、容量不足で省略された数を `stats.omitted` で確認します。
- `outer` は割り当てた範囲、`content` は描画に使える範囲、`clip` は判明している場合の入力領域です。`hit` でクリック先を調べ、操作できない表示要素も調べたいときは `pick` を使います。どちらもイベントを送りません。実際の入力処理では無効状態やモーダル、ドラッグ中の入力先も考慮します。
- Enter で確定できない場合は `input_issue` を確認します。ピッカーでは入力欄と結果欄の範囲、一致数、表示中の先頭位置、選択項目の元データ上の位置も記録します。複数選択では絞り込みで隠れた項目もチェック数に含めます。アプリ独自の検証は別に行われます。
- 自前の描画を調べるときは `sink.reset(true)` の後に、描画順に `sink.note` で記録します。固定の ID と実際に使った領域を渡します。[Files の記録処理](../examples/files_layout.zig)と[描画処理](../examples/files_view.zig)を参照してください。

対話アプリでは描画後に画面を固定し、検査中のイベントはすべて `frozen.event` だけに渡します。`.quit` が返ったら検査を閉じ、次の操作を受ける前にアプリを再描画して入力領域を復元します。記録先が null でも文字、色、属性は調べられます。未描画の画像配置がある場合はセル表示へ切り替えます。最後に `deinit` で画面と記録を解放してください。

### 選択中のタブや行の文字幅を調べる

現行のチェックアウトでは、選択中のタブやリストの行に何列使えるかを確認できます。固定画面の `Frozen  2/3  10 in 8` は「3 件中 2 件目の名前に 10 列必要で、使えるのは 8 列」という意味です。**Tab** を押すと、その項目の絶対座標と大きさを確認できます。フォーカスがある場合は選択中の名前から検査が始まります。

上の Zig ファイルに次のテストを追加します。16 列の画面では先頭部分だけ、24 列の画面では同じ名前が最後まで表示されます。

```zig
test "a tab reveals its full name as the pane grows" {
    const V = ui.view.UI(enum { page });
    var model = struct { page: ui.widgets.Selection = .{ .index = 1 } }{};
    var grid = try ui.Grid.init(std.testing.allocator, 24, 1);
    defer grid.deinit();
    var recorder = ui.inspection.Recorder(1){};
    const sink = recorder.sink();
    var view = V{ .inspector = sink };
    const tabs = V.tabs(.page, &.{ "請求書作成", "請求書履歴", "設定" });

    const narrow = grid.canvas().view(.{ .w = 16, .h = 1 });
    try view.tryDraw(&model, narrow, tabs, null);
    const before = sink.records()[0];
    try std.testing.expect(before.selection.?.index == 1);
    try std.testing.expect(before.text_cells == 10 and before.textWidth() == 8);
    try std.testing.expect(before.reason == .text and before.input_issue == null);

    try view.tryDraw(&model, grid.canvas(), tabs, null);
    const after = sink.records()[0];
    try std.testing.expect(after.textWidth() == 12 and after.reason == null);
}
```

`selection.index` は 0 始まりです。`selection.slot` はスクロールバーを除いた範囲です。`textWidth()` では、さらに選択マークと余白を除きます。末尾が省略されても先頭の文字が読めれば Enter で確定できます。項目を識別できる文字が一つも収まらない場合は `input_issue` が `.unreadable` になります。取り違えるおそれのある操作には、短く区別しやすい名前を付けてください。

## 選択行の文字を 256 色でも確認する

上のファイル名の省略記号にカーソルを移すと、**Contrast** に RGB で 8.44、標準の xterm パレットに変換した場合は 7.66 と表示されます。幅が狭いときは **Tab** を押し、**RGB ratio** と **256 ratio** の行までスクロールします。計算には検査用カーソルを重ねる直前の文字色と背景色を使います。反転しても比率は同じです。端末の減光処理、独自パレット、白黒表示で実際に使われる色は反映できません。

[デザインシステム](DESIGN.ja.md)の補足文字を変えると、行を選択して初めて読みにくくなることがあります。標準テーマで `7 KiB` の `i` を調べてみましょう。通常の文字に対する目安を 4.5 とします。

| 文字色 | 行の状態 | RGB | 256 色 |
| --- | --- | ---: | ---: |
| `#B094C0` | 通常 | 6.56 | 5.61 |
| `#B094C0` | 選択中 | 4.70 | 4.34 |
| `#B99CC6` | 選択中 | 5.18 | 6.25 |

中央の行は 256 色のときだけ目安を下回ります。次のテストは少し明るい色を使い、丸める前の値で両方の表示を検査します。文字色を `0xb094c0` に戻すと、失敗を再現できます。

```zig
test "check the final color of selected metadata in both terminal modes" {
    var grid = try ui.Grid.init(std.testing.allocator, 32, 2);
    defer grid.deinit();

    const system = ui.design.System{ .styles = .{ .secondary = .{ .fg = 0xb99cc6 } } };
    for (0..2) |y| {
        const line = grid.canvas().view(.{ .y = y, .w = 32, .h = 1 });
        _ = ui.workspace.row(line, system, .{
            .label = "東京.md",
            .meta = "7 KiB",
            .state = .{ .selected = y == 1 },
        });
        const cell = line.get(29, 0);
        try std.testing.expect(cell.cp == 'i');
        const ink = cell.style;
        inline for (.{ .rgb, .indexed }) |mode| {
            const ratio = ui.testing.contrastRatio(ink.fg, ink.bg, mode).?;
            try std.testing.expect(ratio >= 4.5);
        }
    }
}
```

## JavaScript / TypeScript のビューを記録する

JS では 1 回の描画結果を読み取り専用のデータとして取得できます。画面全体にも、一部の領域にも使えます。座標は画面の左上が原点です。ID、配置、描画したスタイルのサンプルが残るので、ID には利用者の情報を含まない固定値を使ってください。

```js
import assert from "node:assert/strict";
import { Tidal, Focus, ViewRecorder, column, text, button } from "tidal-kit";

const ui = await Tidal.create(24, 6);
try {
  const recorder = new ViewRecorder();
  const pane = ui.region({ x: 2, y: 1, width: 6, height: 2 });
  const tree = column({}, text("青い山!"), button("Save", { id: "save" }));
  pane.draw(tree, { recorder, focus: new Focus() });
  const label = recorder.records[1];
  assert.equal(label.textCells, 7);
  assert.equal(label.reason, "text");
  const save = recorder.find("save");
  assert.notEqual(save, undefined);
  assert.equal(recorder.hit(3, 2), save);
} finally {
  ui.destroy();
}
```

描画に失敗したときは `recorder.stats.failed` を確認します。`recorder.reset()` で現在の記録を消去できます。対話式のセル検査とピッカーの確定を拒んだ理由の取得は Zig 向けの機能です。
