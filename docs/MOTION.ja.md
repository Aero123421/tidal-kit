# 端末で動きを設計する

[English](MOTION.md) · [エディターの実装](../examples/easing.zig) · [時間と曲線](../src/bezier.zig) · [端末テスト](../tests/easing.py)

![480ミリ秒の動きのうち192ミリ秒が経過し、青い点が移動距離の30%まで来たところ。赤い2点で曲線を調節する](easing.png)

時間が 40% 過ぎたところで、青い点はまだ全体の 30% しか進んでいません。白抜きの丸は 48 ミリ秒ごとの位置で、間隔が狭いところほどゆっくり動きます。この曲線は始めに少し後ろへ引き、最後は目標を通り越して戻るため、両端にも丸が集まっています。

## 調整した曲線を持ち出す

```sh
zig build apps -Doptimize=ReleaseSafe
zig-out/bin/easing
zig-out/bin/easing --curve ease-out --duration 180 --css
zig-out/bin/easing --curve '0.33,-0.37,0.67,1.37' --samples 11
```

パネルを開くときや、選択位置を移すときの動きを試せます。3 番目のコマンドは `180ms cubic-bezier(0, 0, 0.58, 1)` を出力します。最後のコマンドは、経過ミリ秒、全体に対する経過時間の割合、その時点の位置を CSV に書き出します。アプリでも同じ関数で位置を求められます。

| 目的 | 操作 |
| --- | --- |
| 制御点を動かす | A か B をドラッグ。または `a`、`b` で選んで矢印キーで 0.01 ずつ移動。端末が修飾キーを伝える場合は Shift で 0.1、Alt で 0.001 刻み。 |
| 再生時間を変える | `d` に続けて矢印キーで 1 ミリ秒、Page Up / Down で 100 ミリ秒。スライダー上のドラッグやホイールも使えます。 |
| 特定の時点を見る | 制御点以外のグラフ上をクリックまたはドラッグ。`[` と `]` は 10% 刻み、`t` に続けて矢印キーは 0.1% 刻み。 |
| 再生する | Space または Play で最初から再生。もう一度押すと一時停止。 |
| 比べる | `1`〜`6` で曲線を選択。`u` で元に戻し、`U` でやり直し。`r` で起動時の曲線と再生時間に戻します。 |
| 終える | Enter で端末を復元してから設定を出力。`q` は出力せずに終了。`?` で操作一覧を表示。 |

上部の **Enter  export CSS** または下部の **Enter CSS** をクリックしても出力できます。同じ項目の上でマウスの左ボタンを押して離します。途中でポインターが外れると操作を取り消します。下部のほかの単独キーの項目も同様です。`1-6` や `u/U` のように複数のキーが並ぶ項目はキーボードで操作します。

ドラッグ 1 回が 1 回分の履歴になります。途中で Esc を押す、端末からフォーカスが外れる、操作中の領域の位置や寸法が変わる、のいずれかでプレビューを取り消します。Tab と Shift+Tab で制御点とスライダーを順に選択できます。34 列 × 10 行を下回ると、必要な広さに戻るまで編集と確定を止めます。

再生時間は 50〜2,500 ミリ秒。座標は小数点以下 3 桁までで、横軸は 0〜1、縦軸はエディターでは −0.5〜1.5 の範囲を扱えます。数値をカンマで区切った形でも `cubic-bezier(x1, y1, x2, y2)` でも指定できます。`--samples N` は両端を含む 2〜10,001 個の時点を等間隔に出力します。

標準入力か標準出力をリダイレクトした場合、通常は設定を 1 行出力して終了します。エディターを操作しながら結果だけを取得するには `--tty` で制御端末を開きます。以下の例ではキャンセル時に CSS を出力しません。

```sh
value=$(zig-out/bin/easing --tty --curve ease --duration 240) &&
  [ -n "$value" ] && printf 'transition: transform %s;\n' "$value"
```

左は B をキーで少し動かしてから端末の幅を狭めた状態です。操作欄が下に移ります。右は `--images=cells` で点字を使って描画した例です。`--mono` で色に頼らずフォーカスが分かるか確認できます。`--snapshot` と `--svg` はセル表示を書き出します。`--width` と `--height` で寸法も指定できます。

<p>
  <img src="easing-narrow.png" width="37%" alt="57列の端末で制御点Bを0.660に移動">
  <img src="easing-cells.png" width="61%" alt="軸のラベルと反転した制御点Aを点字の曲線に重ねた画面">
</p>

## 動いている間だけ描画する

モデルに状態を持たせ、入力で目標を決めます。描画のたびに現在値を求め、動いている間だけ次の描画を要求します。次のテストでは時計を手動で進めます。リポジトリ内で `meter.zig` に保存して `zig test --dep tidal -Mroot=meter.zig -Mtidal=src/root.zig` で実行できます。

```zig
const ui = @import("tidal");
const std = @import("std");

const Meter = struct {
    level: ui.motion.Transition,
    target: f64 = 1,
    displayed: f64 = 0,

    pub fn event(m: *Meter, ev: ui.input.Event) ui.app.Action {
        if (ev != .key or ev.key.code != .left) return .ignore;
        m.target = 0;
        return .redraw;
    }

    pub fn draw(m: *Meter, c: ui.Canvas, frame: ui.app.Frame) void {
        const now = frame.seconds;
        m.level.retarget(now, m.target, 0.4, .ease_in_out) catch unreachable;
        const sample = m.level.sample(now, frame.reduced_motion) catch unreachable;
        m.displayed = sample.value;
        ui.widgets.progress(c, @floatCast(sample.value), .{});
        if (sample.active) _ = frame.requestFrame(60);
    }
};

test "reverse at the midpoint and sleep after reaching zero" {
    var meter = Meter{ .level = try ui.motion.Transition.init(0) };
    var screen = try ui.testing.init(std.testing.allocator, &meter, 32, 1, .{});
    defer screen.deinit();
    _ = screen.step(0);
    _ = screen.step(200);
    try std.testing.expectApproxEqAbs(0.5, meter.displayed, 1e-10);
    _ = screen.press(.left);
    _ = screen.step(0);
    try std.testing.expectApproxEqAbs(0.5, meter.displayed, 1e-10);
    _ = screen.step(410);
    try std.testing.expectEqual(0.0, meter.displayed);
    try std.testing.expect(screen.step(1000) == null);
}
```

- **時刻** は単調増加する時計の秒数です。`screen.step` はミリ秒単位で進みます。同じ目標、所要時間、曲線を指定しても開始時刻は変わりません。途中で向きを変えるとその時点の位置から動き、所要時間が 0 ならすぐに目標に着きます。
- **曲線** は経過時間を位置に変換します。外部入力には `ui.motion.Bezier.init(0.33, -0.37, 0.67, 1.37)` で座標を検査できます。`curve.at(t)` は時間を 0〜1 に収め、位置が端を超える動きも保ちます。`curve.range()` を使うと、動き全体の最小値と最大値に合わせて目盛りを固定できます。不透明度なら出力も 0〜1 に収めてください。
- **次の描画の要求** は 1 回分です。1〜240 fps のうち最も速い要求が優先され、先に別の再描画があればその要求は置き換わります。描画頻度の上限や端末出力の遅れに備え、フレーム数からではなく経過時間から位置を求めます。描画から戻ったらフレームや要求用コールバックを使わないでください。
- **動きを減らす設定** は `TIDAL_REDUCED_MOTION` または `REDUCE_MOTION` で指定します。たとえば `TIDAL_REDUCED_MOTION=1` ならすぐに目標に着きます。フォーカス通知が有効なときは、端末からフォーカスが外れている間も要求を見送ります。時間は進むので、再生を止める場合はフォーカスを失った時点で一時停止します。

## ドラッグ中の描画回数を抑える

ポインターが動くたびにモデルを更新し、再描画を要求します。上限を指定すると要求がまとまり、ポインターが止まった後も最後の位置が表示されます。アニメーションにも同じ上限が適用され、上限の指定だけで定期描画は始まりません。[曲線エディター](../examples/easing.zig) は 60 fps、[ログの逐次表示](../examples/stream.zig) は 30 fps に設定しています。

指定範囲は **1〜240 fps**、**0** で上限なしです。C、Rust、Go、Python では同じソースからビルドしたネイティブライブラリを使ってください。配布済みの v2.0.0 SDK は新しいフラグに対応していません。

| 言語 | 30 fps に制限する設定 |
| --- | --- |
| Zig | `ui.app.Options` に `.max_redraw_fps = 30` を指定。Zig では 240 を超える値は 240 になります。 |
| C / C++ | `program.flags |= TIDAL_MAX_REDRAW_FPS(30);` を設定。直接呼び出す場合は `tidal_app_open_ex`、`tidal_app_open_into`、`tidal_test_create` にこのフラグを渡します。 |
| [Rust](../bindings/rust/tests/pacing.rs) | `impl App` に `fn max_redraw_fps(&self) -> u16 { 30 }` を追加。自分でイベントを取り出す場合は `options.open_with_pacing(focused_input, 30)?` を使います。 |
| [Go](../bindings/go/README.md#limit-redraws-during-input-bursts) | アプリに `func (*model) MaxRedrawFPS() int { return 30 }` を追加します。 |
| [Python](../bindings/python/tidal_tests/app.py) | `App`、`run_async`、`TestScreen` に `max_redraw_fps=30` を渡します。 |
| [JavaScript / TypeScript](../examples/approvals.mjs) | `runApp` に `maxRedrawFps: 30` を渡します。 |

C ではフラグを一度だけ設定します。マクロは実行時の引数を 1 回だけ評価します。範囲外の値を指定すると、セッションやテスト画面の作成に失敗します。`__builtin_constant_p` がないコンパイラーで静的に初期化する場合は、`(30u << TIDAL_MAX_REDRAW_FPS_SHIFT)` のように範囲内と分かっている定数を使います。

ネイティブでは入力、タイマー、起床通知、終了の処理は描画を待ちません。リサイズや実際のフォーカス変更ではこの上限を外して描画し、そこから間隔を数え直します。C でイベントを取り出す場合は `TIDAL_IDLE` が返っても保留中の描画が残ります。Node の [runApp](../bindings/js/app.js) ではリサイズやフォーカス変更の反映も次の描画時刻まで待つことがあります。[TestScreen](../bindings/js/testing.js) では `await screen.render(deltaSeconds)` で明示的に描画します。

**ネイティブの手動時計で連続入力を確認する**には、上限を 10 fps に設定し、定期処理とアニメーションを止めます。初回描画の直後に 3 回編集し、毎回再描画を要求します。99 ms 進めると、モデルには 3 回分の編集が反映され、画面は前の表示のままです。さらに 1 ms 進めると 3 回分が一緒に表示されます。大きく進めても描画は最大 1 回で、そこから次の間隔が始まります。Zig の `step` と [C の `tidal_test_step`](../tests/native_test_screen.c) はミリ秒、Rust の `step` と Go の `Step` は期間型、Python の `advance` は秒で指定します。

## 別の言語から使う

| 言語 | 描画時の値 | 次の 1 回を要求 |
| --- | --- | --- |
| [Rust](../bindings/rust/README.md#animate-only-while-a-value-changes) | `level.sample_frame(frame)?` | `ui.request_frame(60)?` |
| [Go](../bindings/go/README.md#animate-only-while-a-value-changes) | `level.Sample(frame.Seconds, frame.ReducedMotion)` | `s.RequestFrame(60)` |
| [Python](../bindings/python/README.md#request-a-frame-while-a-value-is-changing) | `level.sample(frame.seconds, frame.reduced_motion)` | `ui.request_frame(60)` |
| [JavaScript と TypeScript](../bindings/js/README.ja.md) | `level.sample(frame.time, frame.reducedMotion)` | `frame.requestFrame(60)` |
| [C](../include/tidal.h) | `tidal_transition_sample(&level, f.seconds, f.reduced_motion, &value)` | `tidal_request_frame(ctx, 60)` |

[C のコールバック実行ループ](../include/tidal_app.h) は描画の準備を自動で行います。自分でイベントを取り出す場合は DRAW の後に 1 回 `tidal_app_prepare_frame` を呼び、`tidal_frame_info` から時刻を得て、描画後に `tidal_app_present` を呼びます。

描画と当たり判定は [グラフの座標変換](../examples/ease_plot.zig)、[ポインターの対応付け](VIEWPORT.ja.md)、[ベクター描画](VECTOR.ja.md) にまとめました。時間の調整には [スライダー](SLIDER.ja.md) を使うとドラッグの状態管理も任せられます。
