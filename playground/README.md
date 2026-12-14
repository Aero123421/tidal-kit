# Tidal Kit Playground

All four HTML files work offline. Open a file directly in a modern browser. Japanese browsers start in Japanese and all others start in English. Use the language button in the header, or open **Help** with **?** in Studio. The choice lasts until you reload. Studio’s canvas labels and Session’s two original PNGs stay as drawn. The help, controls and sample conversation switch in place.

ブラウザの言語が日本語の場合は日本語、それ以外は英語で開きます。上部の言語ボタンで切り替えられます。Studio では「操作」または **?** で言語ボタンを表示します。設定は再読み込み時に戻ります。`language.js` を変更した場合は 4 つの HTML を再生成してください。

## Terminal demo

Download [TidalDemo.html](../TidalDemo.html) and open it in a browser with WebAssembly. Select a scene with the tabs or press **Tab** inside the terminal. **Shift + Tab** returns to the page controls. The size selector changes the actual cell grid. **SVG** saves the visible frame with the same writer as `zig build demo -- --svg`.

- **Horizon** lets you drag a wave probe. The preview starts at two seconds, the time used in the README.
- **Orbit** lets you turn the knot by dragging or pressing **WASD**. Press **R** to reset its orientation.
- **Type** accepts typing, pastes and text from the input below the grid. Use that input for an IME or a phone keyboard. The line holds up to 512 UTF-8 bytes.

The [Zig bridge](../examples/demo_web.zig) is private to the page. The [browser host](demo.js) draws the grid and sends input to the real example. No terminal emulator or image protocol is required. Test the terminal version separately for font metrics, color support and input behavior.

Build with Zig 0.14.1. The first check compares four SVG frames with the [native reference captures](../tests/showcase.py). The second needs Playwright and Chromium.

```sh
zig build demo-web
python3 playground/demo.py
node tests/demo_web.mjs
python3 playground/demo_check.py
```

[端末デモ](../TidalDemo.html)を保存して開くと、Zig をインストールせずに 3 画面を試せます。端末の大きさを選び、波や結び目をドラッグしてみてください。Type の画面下にある入力欄では日本語を変換して挿入できます。SVG ボタンで現在の画面を保存できます。

## Widget gallery

Open [TidalKit.html](../TidalKit.html) and choose a **Shortcut bar** style. Click a shortcut or focus the preview with Tab. **Space** toggles playback, **→** pauses and steps one frame, and **0** pauses at the start. Try Floating or Toolbar in a narrow window. The meter moves up to make room. Copy the code to `main.mjs` in a project with `tidal-kit` installed and run `node main.mjs` with Node.js 20 or later. The terminal sample accepts the same clicks and keys. Press **Esc** or **Q** to quit. Set `TIDAL_REDUCED_MOTION=1` to start paused.

[TidalKit.html](../TidalKit.html) の「キーガイド」で表示形式を選びます。プレビュー内のキーをクリックするか、Tab でプレビューに移動して操作できます。**Space** で再生と一時停止を切り替え、**→** で一時停止して 1 コマ進み、**0** で先頭に戻って停止します。端末で試すには、`tidal-kit` を導入済みのプロジェクトにコードを `main.mjs` として保存し、Node.js 20 以降で `node main.mjs` を実行します。端末でも同じクリック操作とキーが使えます。**Esc** または **Q** で終了します。`TIDAL_REDUCED_MOTION=1` を指定すると一時停止した状態で起動します。

The gallery and Session use [`CanvasRenderer`](../bindings/js/README.md) from `tidal-kit/canvas`. It draws the changed cells from a live Tidal screen. Blocks and Braille use pixel geometry. Text uses browser fonts, so its shape may differ from a terminal. The host page provides input, keyboard shortcuts and accessible descriptions.

`python3 playground/build.py` で JavaScript モジュールと `tidal.wasm` を埋め込み、プロジェクト直下に `TidalKit.html` を作ります。HTML 単体で動作します。WebAssembly と Intl.Segmenter に対応するブラウザで開いてください。

ギャラリーと Session は [`CanvasRenderer`](../bindings/js/README.ja.md) で画面の差分を描きます。ブロックと点字はセルをピクセルに分割して描き、文字にはブラウザのフォントを使います。字形は端末と異なることがあります。入力・ショートカット・読み上げ用の説明はページ側で用意します。Signal、Orbit、Bars（模擬データ）では設定を反映した Node.js 用コードをコピーできます。編集した文字列やコードを実行する機能はありません。

Run `python3 playground/check.py` with Playwright, Chromium and Node.js 20+ to test the offline gallery and its copied samples. The samples run on Tidal’s headless test screen using the local JS binding.

Playwright、Chromium、Node.js 20 以降を使って `python3 playground/check.py` でギャラリーの操作、`python3 playground/canvas_check.py` で描画と座標変換を検証できます。ブラウザの実行ファイルは環境変数 `CHROMIUM` で指定できます。

各プレーヤーの確認スクリプトは既定で `file://` から読み込みます。ローカルファイルのナビゲーションが無効なテスト環境では `TIDAL_IN_MEMORY=1` を設定すると生成済み HTML の中身をそのまま読み込みます。オフラインで描画と操作を試せますが、ファイルを開く操作は検査しません。

## Tidal Studio

`zig build studio-web -Doptimize=ReleaseSafe` の後に `python3 playground/studio.py` を実行します。プロジェクト直下の TidalStudio.html に Wasm、操作用の JavaScript、ライセンスを埋め込みます。配布前の比較は `python3 playground/studio.py --verify` です。`python3 playground/studio_check.py` でオフラインの Chromium を使い、通常再生・動きを減らした状態の両方で入力とサイズ変更を試験します。詳しい操作は [Studio](../docs/STUDIO.md) にあります。

## Agent session

Run `python playground/session.py` after changing `tidal.wasm`, the session modules, the two example PNGs or the web template. Open `TidalSession.html` from disk. It contains the same sample and session controller as `node examples/session.mjs`. Browser controls replace the terminal shortcut rows. The image pane shows the original files. Run `python playground/session_check.py` with Playwright and Chromium installed. Set `CHROMIUM` to select a browser executable.
