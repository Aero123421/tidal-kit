# 通知を止める時間帯を端末で選ぶ

[English](QUIET-HOURS.md) · [CLI](../examples/quiet-hours.mjs) · [文字盤](../examples/quiet-hours/dial.mjs) · [操作テスト](../tests/quiet-hours.test.mjs)

毎日何時から何時まで通知を止めたいかを、24 時間の文字盤で選ぶ作例です。選んだ時刻だけを出力します。タイムゾーンの解釈、夏時間の扱い、通知設定への反映は呼び出し側が担当します。試してもシステムの設定は変わりません。

Node.js 20 以降を用意し、リポジトリまたは展開したフル SDK のルートで実行してください。必要な Wasm は 2 つとも同梱しています。

```sh
node examples/quiet-hours.mjs
```

![22時30分から日付をまたいで7時15分まで、8時間45分の休止時間を選んだ画面](quiet-hours.png)

両端のつまみをドラッグできます。リングをクリックすると近いほうが動きます。**Tab** で開始と終了を切り替え、**← →** で 5 分、**Shift+← →** で 1 分、**↑ ↓** で 1 時間ずつ調整します。`2315` と打つと 23 時 15 分に、`23:15-06:40` を貼り付けると開始と終了が一緒に変わります。**Space** で選択範囲を反転、**r** で初期値に戻します。

**Enter** で端末を元に戻してから JSON を 1 行出力します。ドラッグ中や時刻の入力途中に **Esc** を押すと、その操作だけを取り消します。編集していないときの **Esc** は何も出力せずに終了します。**q** と **Ctrl+C** でもすぐに終了できます。

## 結果を別のコマンドに渡す

標準入力と標準エラーを端末につないだまま、標準出力だけをパイプに渡します。自動選択では操作画面が標準エラーに移り、文字セルで描画されます。

```sh
node examples/quiet-hours.mjs --start 23:15 --end 06:40 |
  node --input-type=module -e '
    let text = "";
    for await (const chunk of process.stdin) text += chunk;
    if (text) console.log(JSON.parse(text).durationMinutes);
  '
```

時刻を変えずに **Enter** を押すと、休止時間を分に換算した `445` が出ます。取り消した場合は何も出ません。指定できる長さは 1 分から 23 時間 59 分までです。終了が開始より早ければ翌日の扱いです。開始と終了が同じ場合、入力途中の場合、貼り付けた時刻に誤りがある場合は確定できません。

引数なしで起動し、そのまま確定したときの出力です。

```json
{"start":"22:30","end":"07:15","durationMinutes":525,"overnight":true}
```

## 表示の違いを確認する

[文字セル版](quiet-hours-cells.png)では文字盤に 6 時間ごとの目盛りを文字で重ねます。[幅が狭いとき](quiet-hours-narrow.png)は大きな数字を省き、開始・終了の欄で正確な時刻を読めるようにしています。`NO_COLOR=1` では選択中の項目に印を付けて文字だけで表示します。18 列または 5 行に満たないときは、両方の時刻が再び見えるまで確定を受け付けません。

```sh
node examples/quiet-hours.mjs --images=cells
node examples/quiet-hours.mjs --snapshot 18 5
node examples/quiet-hours.mjs --svg 96 24 > wide.svg
node examples/quiet-hours.mjs --svg 18 5 > compact.svg
node --test tests/quiet-hours.test.mjs
```

同じ描画関数から [96 × 24 の文字盤](quiet-hours.svg)と [18 × 5 の入力欄](quiet-hours-compact.svg)を書き出します。テストでは両方をメモリ上で再生成し、公開画像とバイト単位で照合します。[各言語で画面を保存する方法](SNAPSHOTS.ja.md)も参照してください。

[SIXEL 対応の xterm](quiet-hours-sixel.png) では、1 セルの実測値が幅 12、高さ 24 ピクセルの場合に `--images=sixel:12x24` を指定できます。[撮影時の設定](TERMINAL-CAPTURES.md)も参照してください。

## 自分のアプリに取り入れる

- [文字盤](../examples/quiet-hours/dial.mjs)は目盛りを別の描画面に保存します。[角度に沿ったグラデーション](PAINTS.ja.md)の継ぎ目を、選択されていない区間の中央に置きます。マウス位置はセル単位でもピクセル単位でも `paneMap` で同じ角度に変換できます。
- [画面の配置](../examples/quiet-hours/view.mjs)では[横幅の配分](ARRANGE.ja.md)に応じて文字盤を省略します。大きな数字は隣り合うセルの背景色で描き、フォントによる隙間を避けています。[キー操作の案内](HINTS.ja.md)の表示位置をクリック判定にも使います。
- [入力処理](../examples/quiet-hours/picker.mjs)は[ドラッグ](GESTURES.ja.md)が完了するまで元の時刻を保持します。フォーカスを失ったり、端末のサイズが変わったりした場合はその時刻に戻します。[擬似端末テスト](../tests/quiet_hours.py)で出力の分離、取り消し、端末の復元を確認できます。
