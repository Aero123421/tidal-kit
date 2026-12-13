# Tidal Studio

[TidalStudio.html](../TidalStudio.html) を保存して WebAssembly 対応ブラウザで開くと、オフラインで動きます。Zig で生成した RGB 画像を Canvas に転送します。HTML には描画コードとフォントの輪郭が入っています。

![Orbit の実出力](studio.jpg)

## 端末から起動する

展開した tidal-kit フォルダで実行します。

```sh
sh demo.sh studio
sh demo.sh studio --eco --scene 2
sh demo.sh studio --cells
sh demo.sh studio --compress --budget 2000000
sh demo.sh studio --still --scene 3
```

Windows では PowerShell から `.\dist\windows-x64\bin\studio.exe --cells` を実行します。ソースからなら `zig build studio -Doptimize=ReleaseSafe` です。

| 操作 | 効果 |
| --- | --- |
| 1 / 2 / 3、左右キー | Orbit、Silk、Alpine を選択。スライダー選択中の左右キーは値を調整 |
| Space | 再生・停止。動きを減らす設定では1ステップ進む |
| ↑ / ↓ | 速度を 0.25〜2 倍の範囲で調整。スライダー選択中はその値を変更 |
| A、I / K、B / N、R | 設定を表示、光の強さ、明るさ、初期値に戻す |
| H | 作品のみを表示。H または Esc で戻る。ピクセル表示ではクリックでも復帰 |
| Tab / Shift+Tab、Enter | ピクセル表示のフォーカス移動、決定 |
| M | 端末でピクセル起動時のみ、同じ状態のまま文字セル表示と往復 |
| Q / Ctrl+C | 端末で終了 |
| ? / S | ブラウザでヘルプ表示、表示中のフレームを PNG 保存。タッチ操作では「操作」から「PNGを保存」 |

端末の標準設定は 960 × 640 以内で定期描画を毎秒20回までに抑えます。実寸と縦横比に合わせて縮小します。`--fps 1` 〜 `--fps 60` で変更でき、`--eco` は上限を 640 × 400、毎秒12回にします。入力イベントやリサイズでも再描画します。静止時は定期描画が止まります。

画像表示時に `--compress` を付けると効果のあるタイルだけを可逆圧縮します。`--budget 2000000` はアニメーションの転送目標を毎秒 2,000,000 B にし、前回の送信量に応じて描画間隔を調整します。操作直後や初回の出力は目標を超える場合があります。どちらも既定で無効です。

`--auto` はローカルの Kitty / Ghostty を示す環境変数がそろうと画像プロトコルを選びます。SSH やマルチプレクサーの検出時、NO_COLOR が空でないとき、未知の端末では文字セルを選びます。画像が出ない環境では `--cells` を使います。`--kitty` はプロトコル対応が分かっているときの明示指定です。文字表示の目安は 100 列 × 30 行以上です。

## 静止画と動画

標準出力をファイルに向けると、端末の能力と関係なく画像を作れます。引数は幅、高さ、シーン内の秒数です。以下は POSIX シェルでの例です。

```sh
sh demo.sh studio --scene 3 --frame 1440 900 2.5 > alpine.ppm
```

[操作を含む動画の生成](FILM.md) · [ライブラリの構成](ARCHITECTURE.md) · [表示を切り替える小さなアプリ](HYBRID.md)

## 文字端末での表示例

![120列36行の Alpine を端末の文字と色で描いた状態](cells.jpg)

`--cells --still --scene 3` を使い、Linux の擬似端末から取得した出力を 120 列 × 36 行で再現しました。操作項目は端末の文字で表示し、作品は1文字あたり上下2色に変換しています。フォントや色の対応状況で見え方が変わります。
