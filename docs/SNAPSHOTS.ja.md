# 画面を保存してレビューする

[English](SNAPSHOTS.md) · [テスト用の画面](TEST-SCREEN.md) · [画像とセルを重ねる](PANES.ja.md)

リサイズで表示が崩れたときは、列数と行数、操作の順番、結果の画面を一緒に記録すると再現しやすくなります。[Quiet Hours](QUIET-HOURS.ja.md) で同じ時間帯を表示してみます。18 列まで狭めると文字盤が消え、翌日を示す `+1d` と所要時間は残ります。

![96 列の画面。文字盤の横に開始時刻 22時30分と翌朝の終了時刻 7時15分が並ぶ](quiet-hours.svg)

![18 列の画面。両方の時刻と 8 時間 45 分の長さが 5 行に収まる](quiet-hours-compact.svg)

Node.js 20 以降で、リポジトリのルートから実行します。端末を開かずメモリ上に描画するため、標準入力をリダイレクトした状態でも使えます。最後のコマンドでは文字だけを確認できます。

```sh
node examples/quiet-hours.mjs --svg 96 24 > wide.svg
node examples/quiet-hours.mjs --svg 18 5 > compact.svg
node examples/quiet-hours.mjs --snapshot 18 5
```

[作例のテスト](../tests/quiet-hours.test.mjs)では、生成した SVG と掲載画像をバイト単位で比較します。時間で変化する画面には[テスト用の時計](TEST-SCREEN.md)を使い、同じ入力を流して同じタイミングで保存します。選択結果や文言を検証するときは値や表示範囲を直接比較し、配置や配色を確認したいときに SVG を使うと、失敗の原因を絞れます。

## 自分の画面を書き出す

いつもの描画先に、最後のラベルやメニューまで描いてから呼びます。下の例ではグラフ用に、単独の点字を円の集合として描きます。点字を文章として扱う場合は、既定の文字表示を使えます。言語名のリンク先に、画面を作るところから動くテストコードがあります。

| 言語 | 点字を円として書き出す呼び出し |
| --- | --- |
| [Zig 0.14.1](../tests/svg_parity/main.zig) | `try t.snapshot.writeSvgWithOptions(&ui.grid, out, .{ .mode = ui.mode, .vector_dots = true });` |
| [Rust](../tests/svg_parity/main.rs) | `let svg = ui.snapshot_svg(SvgOptions { vector_dots: true })?;` |
| [Go](../tests/svg_parity/main.go) | `svg, err := ui.SnapshotSVG(t.SVGOptions{VectorDots: true})` |
| [C11](../tests/svg_parity/main.c) | `uint32_t size = tidal_snapshot_svg(ui, 1, NULL, 0);` |
| [Python](../tests/svg_parity.py) | `svg = ui.snapshot_svg(vector_dots=True)` |
| [JavaScript / TypeScript](../tests/svg_parity/main.mts) | `const svg = ui.snapshotSvg({ vectorDots: true });` |

C では `TIDAL_RENDER_ERROR` を確認し、`size` バイトを確保して、同じ画面で `tidal_snapshot_svg(ui, 1, data, size)` を呼びます。戻り値が `size` と一致することを確認してください。容量不足の場合、出力先は変化しません。末尾の NUL は付かないため、バイナリモードで `size` バイトだけ書き込みます。

Zig の `out` は writer です。ファイルに保存するときはバッファを使うと効率的です。テスト画面の `try screen.writeSvg(out)` は、現在のカラーモードを使い、点字を文字として書き出します。[Zig 0.17.1 用アダプター](../bindings/zig17/README.md)では呼び出し側でバッファを用意します。

## ファイルに残るもの

- 1 セルは **SVG 座標で幅 10、高さ 20** です。フォントは閲覧環境のものを使います。全角文字の描画範囲を分けて、代替フォントによる後続文字の位置ずれを防ぎます。罫線、メーター、半ブロックで作った画像は図形になります。インデックスカラーには標準の xterm 配色、白黒には黒地に白を使います。
- ネイティブ版と Wasm 版のバインディングでは、`draw` 内で転送待ちの画像をセルに変換した表示も記録できます。重ねたラベルも残ります。文字や SVG を書き出しても、次の ANSI 差分や画像転送は保たれます。転送済みの画像については、下地のセルだけが残ります。Zig のストリーム出力は指定したグリッドを直接読みます。元の RGB 画像には [PNG](RASTER.md)、特定の端末での見え方には[実際の端末のキャプチャ](TERMINAL-CAPTURES.md)を使えます。
- **必要なときにだけ書き出してください。** バインディングはコピー前にサイズを調べ、64 MiB を超える SVG を拒否します。画像が転送待ちの場合、一時的なグリッドを使うことがあります。大きな画面は Zig から直接ストリームに出力できます。XML の特殊文字はエスケープされますが、表示した情報はそのまま残ります。共有前にサンプルデータに切り替えるか、描画前に伏せてください。
- 古い ABI 1 のライブラリや独自ビルドの Wasm では `tidal_snapshot_svg` の有無を確認してください。JavaScript では `ui.supportsSnapshotSvg` を参照できます。[言語間の比較テスト](../tests/svg_parity.py)では、同じ SDK で 4 種類の SVG、XML の内容、前後の ANSI 差分 2 回分を照合します。
