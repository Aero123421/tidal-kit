# フォーカス、ポインター操作、モーダル表示

`ui.scene` は画面に描いた部品の位置と、入力を受け取る部品を結びつけます。各部品に安定した `u64` の ID を割り当て、フレームごとに表示位置を登録します。座標が変わっても同じ ID ならフォーカスとドラッグを保持します。

ボタンのすぐ上にメニューを開く、ポインターにツールチップを添えるといった例は、[メニューの配置と入力](POPOVERS.ja.md) にあります。

## 登録と描画

```zig
const ui = @import("tidal");

// 配列と Scene はフレームをまたいで保持します。
var regions: [32]ui.scene.Region = undefined;
var scopes: [4]ui.scene.Scope = undefined;
var scene = ui.scene.Scene.init(&regions, &scopes);

// c は現在の Canvas。リサイズ後は新しいビューを使います。
const bar = c.view(.{ .w = c.w, .h = 1 });
const buttons = ui.layout.split(bar, .horizontal, 1, &.{
    .{ .flex = 1 }, .{ .flex = 1 },
});
scene.beginFrame();
try scene.register(10, bar, .{ .focusable = false });
try scene.register(11, buttons[0], .{ .parent = 10 });
try scene.register(12, buttons[1], .{ .parent = 10 });
scene.endFrame();

ui.widgets.button(buttons[0], "Open", scene.isFocused(11), .{});
ui.widgets.button(buttons[1], "Save", scene.isFocused(12), .{});
```

- Scene は 2 つの配列を借用します。配列の移動や破棄を避けてください。Canvas のポインターを保存せず、画面上の位置と範囲を記録します。1 つの Scene には同じ画面のビューを登録します。
- `register` は毎フレーム、親から子へ、奥から手前へ呼びます。親子の表示範囲が重なる部分だけが子のマウス操作の対象になります。ID は異なるスコープも含めて同一フレーム内で一意にします。
- `endFrame` は以前のフォーカスが残っていなければ最初に操作できる部品を選び、存在しなくなったドラッグ先を解除します。入力は登録が終わってから処理します。登録途中の入力は消費されます。
- 同じスコープで独立した部品を同じ範囲に重ねると、手前の部品だけがフォーカスの対象になります。無効な部品も背面を遮ります。複数の部品で覆われても、自身か子孫に 1 セルでも見える部分があれば、親のフォーカスや入力の伝播は維持されます。
- 画面を縮めてスコープ内の全操作が隠れると、フォーカスは一時的に空になります。最後に選んだ ID だけを記憶し、再度操作できるようになった最初のフレームで、その ID が有効なら復元します。ドラッグや貼り付けの途中経過は引き継ぎません。別の操作に移った後に、以前の部品が戻ってもフォーカスを奪いません。
- `focus(id)` で直接選択できます。`traverse(false)` で次へ、`traverse(true)` で前へ移動します。先頭と末尾は循環します。
- 配列の不足や不正な登録はエラーとして返ります。上の例はエラーを返せる関数を想定しています。`ui.run` の draw 内では登録用の関数を呼び出し、エラー時にはメッセージや縮小表示に切り替えてください。次の `beginFrame` で登録をやり直せます。

| 登録オプション | 既定値 | 動作 |
| --- | --- | --- |
| parent | null | 先に登録した親の ID。入力の伝播先 |
| scope | 親と同じ。親がなければ 0 | キーボードとマウスを受け取れる範囲 |
| focusable | true | Tab の移動先。false でもマウスや子からの入力を受け取れる |
| disabled | false | true なら子を含めて操作不可。背面のクリックも遮る |
| hidden | false | true なら子を含めて操作対象から除外。背面のクリックを通す |
| pointer | true | false なら背面を遮らず、全面を覆われてもキーボードで選択可能。子には影響しない |
| capture | true | 左ボタンを押した部品へ移動・解放を継続配信 |

`hidden` と `disabled` はイベントの設定です。画面の描画や表示色はアプリが制御します。高さまたは幅が 0 の領域は自動的に非表示として扱います。

## 入力ルーティング

同じ読み取りで Enter、Tab、Enter が続くことがあります。最初の Enter でダイアログを閉じたら、モデルの変更と同時に `scene.invalidate()` を呼び、再描画を要求します。次の `endFrame` まで `dispatch` は入力を消費し、古いボタンや親には渡しません。戻る先のフォーカス ID は保持し、ポインターの捕捉は解除します。別に `ui.scene.Press` を持つ場合は `press.sync(&scene)` で押下状態も破棄します。

同じ位置に別の書類を表示するときも、前の書類に対するクリックの続きを受け取らないようにします。OS が保持している入力は次の描画後にも届きます。取り消せない処理では、確認時の書類 ID と版を記録し、確定時にも一致を確認してください。通常の文字入力だけで領域を無効にすると次の文字を落とすので、操作対象が変わるときに限定します。

```zig
const Handler = struct {
    fn receive(selected: *?ui.scene.Id, e: ui.scene.Routed) bool {
        const activate = switch (e.event) {
            .key => |k| k.code == .enter,
            .mouse => |m| m.kind == .press and m.button == .left,
            else => false,
        };
        if (activate and (e.current == 11 or e.current == 12)) {
            selected.* = e.current;
            return true;
        }
        return false;
    }
};

var selected: ?ui.scene.Id = null;
const consumed = scene.dispatch(event, &selected, Handler.receive);
```

`dispatch` は入力を受け取った部品から親へ順にコールバックを呼び、true を返したところで終了します。元の宛先は `e.target`、現在の受け取り先は `e.current` です。親子で異なるスコープは指定できません。コールバック内でモーダルを開閉した場合もその時点で伝播を止めます。

Tab と Shift+Tab は Scene が先に処理します。左ボタンで押した部品がフォーカス不可の場合は、一番近いフォーカス可能な親を選びます。ホイールで選択は変わりません。マウス座標は次の 3 通りで取得できます。

- `e.event.mouse.x` と `y` は元の絶対座標です。
- `e.local` は受け取り先の左上を原点とする座標です。領域外では null になります。ドラッグ中は重なりを考慮しないため、最前面の部品を調べるときは `scene.hit(x, y)` を使います。
- `e.clamped` は領域内で最も近い座標です。範囲選択中にドラッグが外へ出た場合にも使えます。

`scene.hit(x, y)` は最前面の操作可能な ID を返します。`scene.capture(id)` はドラッグを指定した部品に引き継ぎ、`scene.release()` は解除します。左ボタンの解放、端末フォーカスの喪失、スコープ変更、部品の非表示でも解除されます。ドラッグ中の部品が手前の部品に完全に覆われた場合、残りの移動と解放は手前の部品に渡しません。マウスやフォーカス通知を受け取る場合は、端末設定で `.mouse = true` と `.focus = true` を有効にしてください。

## モーダルとポップオーバー

モーダルを開いたときに一度だけ `try scene.push(100)` を呼びます。閉じるときは `_ = scene.pop();` で直前のスコープとフォーカスに戻ります。スコープ 0 は通常画面に予約されています。追加のスコープ 1 個につき Scope 配列の 1 要素を使います。

```zig
// 背面の描画後、同じフレームの endFrame より前に登録。
const dialog = ui.scene.modal(c, "Save changes?", .{
    .width = 44, .height = 7, .dim = 0.6,
});
try scene.register(101, dialog.frame, .{
    .scope = 100, .focusable = false,
});
const ok = ui.layout.center(dialog.body, 12, 1);
try scene.register(102, ok, .{ .parent = 101 });
scene.endFrame();
ui.widgets.button(ok, "OK", scene.isFocused(102), .{});
```

モーダルが開いている間、入力は最上位のスコープだけに届きます。外側のクリックや未処理のキーも dispatch が消費します。Esc で閉じる処理は有効な子またはその親のコールバックに登録できます。空のモーダルでは宛先がなくなるため、閉じる部品を最低 1 つ用意するか、アプリ側で Esc を処理してください。

`modal` は中央に枠を描き、`frame` と枠の内側の `body` を返します。背面の文字を暗くするため、毎フレーム背景を描き直してから呼びます。背景を保持したい場合は `.dim = 0` を指定します。

`ui.scene.popover(c, anchor, "Menu", .{ .width = 28, .height = 7 })` は同一グリッド内の anchor の下にメニューを置きます。下に収まらない場合は上に移し、両方とも狭い場合は広い側に縮めます。`.prefer_above = true` で上を優先し、`.align_end = true` で右端を揃えます。外側を操作可能にするメニューでは通常のスコープを使い、入力を閉じ込めたい場合だけ push します。

## コスト

追加のヒープ確保はありません。ID とヒット領域の検索は登録済み件数に比例します。重複検査を含む全件登録は最悪で件数の 2 乗に比例するため、大量の行には [仮想スクロール](RICHTEXT.md) を使い、リスト本体または可視行だけを登録します。背景の調光は描画面積に比例します。
