# 1つのアプリで文字セルとピクセルを使い分ける

[Paper Tide](../examples/hybrid.zig) は波に浮かぶ紙のヨットを動かすサンプルです。風の強さ、一時停止、波の位相は同じモデルに保持します。文字セルでは点字と端末の文字で、ピクセルでは半透明の操作パネル、ベクターの帆、比例幅フォントで同じ状態を描きます。

![Paper Tide のピクセル表示](hybrid.jpg)

文字セル側の `draw` でスクリーンショットを縮小する場合は [Image.drawQuadrants](IMAGES.md) を使えます。モノクロなら `Image.drawMono`、更新頻度が高く CPU 時間を抑えたい場合は `Image.draw` を選べます。

## まず試す

配布版では `sh demo.sh hybrid` で起動します。ソースからならプロジェクトのルートを開き、Zig 0.14.1 で次を実行します。

```sh
zig build hybrid -Doptimize=ReleaseSafe
```

通常は自動選択です。ローカルの Kitty または Ghostty と判定できる場合はピクセル表示で起動します。SSH、tmux、screen、Zellij、空でない NO_COLOR、判定できない端末では文字セルを選びます。環境変数を使った推定なので、画像が表示されない場合は Q で終了して文字セルを指定してください。

```sh
zig build hybrid -Doptimize=ReleaseSafe -- --cells
```

Kitty Graphics を使えることがわかっている端末では `--cells` の代わりに `--kitty` を指定できます。明示指定では自動判定を通りません。標準入出力は対話端末につなぎます。96列 × 30行程度が目安です。

| 操作 | 動作 |
| --- | --- |
| 左右キー | 風の強さを5ポイントずつ変更します。 |
| Space | 停止と再生を切り替えます。動きを抑える設定では1ステップだけ進みます。 |
| Tab / Shift+Tab | ボタンとスライダーの間でフォーカスを移します。 |
| Enter | スライダーにフォーカスがあれば風を60%に戻し、それ以外は Space と同じです。 |
| 左クリック / ドラッグ | 再生ボタンを押すか、風のスライダーを調整します。 |
| M | ピクセルで起動したとき、文字セルとピクセルを往復します。 |
| Q / Esc / Ctrl+C | 終了します。 |

`--cells` または自動判定で文字セルから起動した場合は、M を押しても画像命令を送信しません。画面が小さくなると操作パネルを省略します。キーボードの操作はそのまま使えます。アニメーションを止めた状態で始めるには `TIDAL_REDUCED_MOTION=1` を設定します。

## 自分のアプリに組み込む

`compress` は画像タイルの可逆圧縮、`bytes_per_second` はアニメーションの出力目標です。どちらも既定で無効です。初回や操作直後には目標を超えることがあります。

`ui.hybrid.run` は呼び出しごとに表示方式を1つ選び、共通のイベントループでアプリを実行します。既存の `ui.run` 用のモデルに `drawPixels` を追加すれば、両方で使えます。

```zig
try ui.hybrid.run(allocator, &model, .{
    .mode = .auto,
    .toggle_key = 'm',
    .compress = true,
    .bytes_per_second = 2_000_000,
    .app = .{
        .fps = 24,
        .terminal = .{ .mouse = true, .focus = true },
    },
    .limit = .{ .w = 768, .h = 480 },
    .max_pixel_fps = 15,
});
```

上の設定では文字で起動したセッションは最大24fps、画像で起動したセッションは切り替え後も最大15fpsです。fps は定期描画の設定で、入力やリサイズでも再描画が起きます。静的なアプリは `.fps = 0` にすると定期描画を省けます。既定の `.mode` は `.auto` です。`.cells` と `.kitty` は明示指定用です。内側の `.app.mode` はセル描画の色設定で、外側の `.mode` と役割が異なります。

モデルのメソッドは次のように分けます。Zig の別モジュールから呼び出すため、それぞれ `pub fn` にします。

| メソッド | 引数と戻り値 | 役割 |
| --- | --- | --- |
| event | `(*Model, ui.input.Event) ui.app.Action` | キー、フォーカス、貼り付けなどを処理し、.ignore、.redraw、.quit を返します。 |
| draw | `(*Model, ui.Canvas, ui.app.Frame) void` | 文字セルで描画します。幅と高さは c.w、c.h です。 |
| drawPixels | `(*Model, ui.raster.Canvas, ui.hybrid.Frame) !void` | ピクセルで描画します。幅と高さは c.surface.w、c.surface.h です。 |
| animating | `(*Model) bool` | 任意。false の間は入力やサイズ変更を待ちます。 |
| pointer | `(*Model, ui.hybrid.Pointer) ui.app.Action` | 任意。ピクセル表示時だけ、マウス入力を描画面の座標で受け取ります。 |

Paper Tide の `tick` が時間を進め、`wave` が0〜1の横位置と波の番号から高さを計算します。両方の描画関数が同じ計算を使います。切り替えは `toggle_key` で有効にします。指定した ASCII キーの入力をライブラリが受け取り、同じ端末セッションと時計を使って次の描画から表示方式を変更します。大文字小文字を区別せず、Ctrl や Alt を伴う入力は対象外です。入力欄のあるアプリでは文字の横取りを防ぐため既定の null を推奨します。

任意の `pub fn modeChanged(m: *Model, mode: ui.hybrid.Mode) void` には変更後の .cells または .kitty が渡されます。この例では古い当たり判定をクリアし、風や再生状態は残します。

## マウスとフォーカス

`ui.controls.Group(Id, 2)` は最大2個の操作対象を保持する例です。Id には `enum { play, wind }` を使います。対象の位置が変わっても ID は維持します。

1. 描画の最初に `group.begin()`、直後に `defer group.end();` を置きます。画面が狭くて途中で戻る場合も、消えた部品のフォーカスやドラッグ状態が解除されます。
2. 表示する対象ごとに `try group.add(.wind, rect, .slider)` のように登録します。領域は `ui.controls.box(x, y, width, height)` で指定します。重なった場合は後から登録した方を優先します。ID の重複、容量超過、無効な矩形はエラーになります。
3. マウスの press、move、release を .down、.move、.up に変換して `group.pointer(phase, x, y)` に渡します。ボタンは押して同じ領域で離したときに通知されます。スライダーはドラッグ中に領域を出ても0〜1の値を返します。フォーカスを失ったら .cancel で中断します。
4. キー操作では `group.next(back)` でフォーカスを移し、`group.focus` で Enter の対象を決めます。`group.active(id)` はフォーカス、ホバー、押下を含む強調表示に使えます。

ピクセル表示で pointer を実装すると、マウスイベントは event に重複して届きません。p.x と p.y は端末が通知したセルの中心を画像座標へ写した値です。物理ピクセル単位のマウス精度は保証されません。文字セル表示では event の mouse にあるセル座標を使い、サンプルでは両軸に0.5を足してセルの中心で判定しています。

## フレーム、合成、転送量

`drawPixels` では frame.clock が共通の時刻・フォーカス・動きの設定、frame.cells が端末の列数と行数です。frame.scratch は描画面と同じバイト数の作業領域です。背景を描いてから `try theme.glass(c, bar, 25, 9, 102, frame.scratch)` でガラス風のパネルを合成し、その上に文字やつまみを置きます。作業領域の初期値は未定義なので、フレームをまたいで保持しないでください。

ピクセル表示は端末の縦横比を維持して limit に収まるサイズを選びます。実寸が取得できない場合は1セルを9 × 18ピクセルと見積もります。RGB24 の描画面と作業領域を合わせて幅 × 高さ × 6 バイトを確保します。768 × 480なら約2.11 MiBです。リサイズ時に大きな領域の確保が必要になると、一時的に旧領域と新領域が共存します。上限は各辺4,096、総画素数8,388,608です。

差分転送で静止部分を省ける場合があります。画面全体を動かす場合は解像度とフレームレートの両方が転送量に影響します。遅い環境では limit と max_pixel_fps を小さくするか、文字セルを選びます。

[サンプル全体](../examples/hybrid.zig) · [パスと変換](VECTOR.md) · [画像の転送と復帰](PRESENTER.md) · [端末と OS ごとの対応範囲](PLATFORMS.md)
