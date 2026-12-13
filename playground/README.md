# Tidal Kit Playground

All three HTML files work offline. Open a file directly in a modern browser. Japanese browsers start in Japanese and all others start in English. Use the language button in the header, or open **Help** with **?** in Studio. The choice lasts until you reload. Studio’s canvas labels and Session’s two original PNGs stay as drawn. The help, controls and sample conversation switch in place.

ブラウザの言語が日本語の場合は日本語、それ以外は英語で開きます。上部の言語ボタンで切り替えられます。Studio では「操作」または **?** で言語ボタンを表示します。設定は再読み込み時に戻ります。`language.js` を変更した場合は 3 つの HTML を再生成してください。

`python playground/build.py` で `bindings/js/index.js` とその隣の `tidal.wasm` を埋め込み、プロジェクト直下に `TidalKit.html` を作ります。HTML 単体で動作します。WebAssembly と Intl.Segmenter に対応するブラウザで開いてください。

波形は Tidal の点字描画、見出しとメーターは text と progress を使っています。Canvas 表示はデモで使う ANSI の CUP、SGR リセット、24 ビット前景色・背景色、UTF-8 の横書きに限定されます。端末入力やその他の制御シーケンスには対応しません。文字セルの幅や結合文字の形はブラウザと端末で異なる場合があります。Signal、Orbit、Bars（模擬データ）の各シーンで設定を反映した Node.js 用コードをコピーできます。編集した文字列やコードを実行する機能はありません。

任意の動作確認には Python と Playwright が必要です。`python playground/check.py` を実行してください。ブラウザの実行ファイルは環境変数 CHROMIUM で指定できます。

3 本の確認スクリプトは既定で `file://` から読み込みます。ローカルファイルのナビゲーションが無効なテスト環境では `TIDAL_IN_MEMORY=1` を設定すると生成済み HTML の中身をそのまま読み込みます。オフラインで描画と操作を試せますが、ファイルを開く操作は検査しません。

## Tidal Studio

`zig build studio-web -Doptimize=ReleaseSafe` の後に `python3 playground/studio.py` を実行します。プロジェクト直下の TidalStudio.html に Wasm、操作用の JavaScript、ライセンスを埋め込みます。配布前の比較は `python3 playground/studio.py --verify` です。`python3 playground/studio_check.py` でオフラインの Chromium を使い、通常再生・動きを減らした状態の両方で入力とサイズ変更を試験します。詳しい操作は [Studio](../docs/STUDIO.md) にあります。

## Agent session

Run `python playground/session.py` after changing `tidal.wasm`, the session modules, the two example PNGs or the web template. Open `TidalSession.html` from disk. It contains the same sample and session controller as `node examples/session.mjs`. Browser controls replace the terminal shortcut rows. The image pane shows the original files. Run `python playground/session_check.py` with Playwright and Chromium installed. Set `CHROMIUM` to select a browser executable.
