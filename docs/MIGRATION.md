# 2.1.0 への移行

[English migration guide](PORTING.md) · [変更履歴](../CHANGELOG.md) · [Rust と Go の導入](INSTALL-NATIVE.md)

1.x の監視デモ（`monitor`、`momus`）と専用のローカル推論サンプルは配布対象から外しました。公開 API の `ui.metrics`、`ui.virtual`、`ui.richtext` は引き続き利用できます。

1.2.0 から移行する場合、次の順に確認します。旧版の記録は後半に残しています。

1. **Zig** は 0.14.1 を使います。モデルが `event`、`draw`、必要に応じて `animating` を実装している場合、呼び出し方は同じです。既存の公開メソッドに `tickIntervalMs` があるとフレームワークが周期更新として認識します。独自の用途なら改名し、使う場合は `pub fn tickIntervalMs(self: *const Model) ?u32` と `pub fn onTick(self: *Model, frame: ui.app.Frame) ui.app.Action` をセットで実装します。
2. **定期処理** を `draw` で行っていたら `onTick` に移します。データを更新したときだけ `.redraw` を返します。`fps` はアニメーションにだけ使い、収集を続ける目的の `.reduced_motion = false` は外せます。[ログ集計の例](LOGS.ja.md) のように完了時刻が分からない仕事には `ui.Waker` と `onWake` を使えます。
3. **既存の Zig アプリ** はアプリ側のコードを残して SDK を差し替え、以下の文字幅やコールバックの変更を確認します。新規作成用の `zig build new` は既存ディレクトリを更新しません。MIT とフォントのライセンスを含む `vendor/tidal` を維持し、アプリ固有のテストを実行します。[導入ガイド](ZIG.md) に最小例があります。
4. **Node.js** の React / Solid アダプター 2.1.0 は `tidal-kit@^2.0.0` を要求します。1.x コアと 2.x アダプターの混在を避け、配布 ZIP の `dist/npm` から使う組を同時に更新します。Node 20 以上、React ~19.2.0、Solid ~1.9.0 の条件は継続します。
5. **C、Wasm、Python、Rust、Go** では C ABI 1 が継続します。製品バージョンと ABI バージョンは独立しています。ヘッダー、バイナリ、ラッパーは同じ配布物から揃えます。[Rust](RUST.md) と [Go](GO.md) の対話 API は 2.0.0 のネイティブ拡張 `tidal_app_open_ex` や `tidal_pick_ex` を使います。1.x の共有ライブラリは先に更新してください。既存の描画関数のシグネチャは同じです。型・定数・公開名の検査は [互換性試験](COMPATIBILITY.md) を参照してください。
6. **Go の import パス** は `tidal.local/kit` から `github.com/Aero123421/tidal-kit/bindings/go/v2` に変更します。`go.mod` の `require` と `replace` も同じパスに揃え、`require` のバージョンは `v2.1.0` を指定します。[ローカル SDK の例](INSTALL-NATIVE.md) はタグやレジストリがなくても利用できます。
7. **静的リンク** は新しいひな形・単体版・`--library` で自動的に選択します。フル SDK のバインディングを直接使うときは Rust で `features = ["static"]`、Go で `-tags tidal_static` を指定します。既存の共有ライブラリ方式は既定のままです。既存アプリには [`--library` で生成した依存ディレクトリ](INSTALL-NATIVE.md#add-tidal-to-an-existing-cli) を組み込めます。Rust では以前の SDK を指す `TIDAL_LIB_DIR` を解除し、Go ではライブラリ差し替え後の最初のビルドに `-a` を付けてください。

## 同じ 2.1.0 の旧候補版から更新する場合

版番号が同じでもバイナリが異なることがあります。新しい ZIP は別のディレクトリに展開します。次の例はアプリのルートで実行し、新しい SDK を `../tidal-kit` に置きます。

**Python の wheel** は旧候補版でも pip がインストール済みと判定する場合があります。アプリの仮想環境で新しい wheel を入れ直し、同梱の例を確認します。

```sh
python -m pip install --no-index --no-deps --force-reinstall --find-links=../tidal-kit/dist/wheels tidal-kit==2.1.0
python -I -m tidal.examples.counter --snapshot
```

**npm のアーカイブ** を使う場合、`npm install` だけでは古い Wasm が残ることがあります。新しいアーカイブを明示し、ロックファイルの変更を確認します。アダプターを使っている場合は同じコマンドに対応するアーカイブも追加してください。

```sh
npm install --ignore-scripts --no-audit --no-fund ../tidal-kit/dist/npm/tidal-kit-2.1.0.tgz
```

**ひな形に同梱した依存先** は、アプリのコードを残し、新たに生成したひな形から Python の `tidal/` または Node の既定の `vendor/tidal-kit/` を丸ごと移します。Rust と Go は[別のディレクトリに依存先を生成](INSTALL-NATIVE.md#commit-and-update-the-dependency)します。Rust で[タイムスタンプを保ったまま同じ場所のアーカイブを差し替える](INSTALL-NATIVE.md#switch-from-the-bundled-archive-to-a-local-build)と、以前のバイナリが再利用されることがあります。

## コントロールが重なる場合

C、Rust、Go、Python のフォーカス管理には、描画する順にコントロールを渡します。後から指定した領域は、無効でも背面のセルを覆います。フォーカスできるのは少なくとも 1 セルが見えているコントロールです。一部だけが見える場合、座標の取得ではクリップ後の矩形全体が返ります。特定のセルについてはヒットテストを使ってください。ドラッグ元が完全に隠れた場合、残りの移動とボタン解放は消費済みになります。対象が空でも消費済みの入力をほかの操作に渡さないでください。

Node では、表示領域がなくなっても、ツリーに残っているモーダルが背面への入力を防ぎます。ダイアログは仮想リストの行の外に置きます。フォーカス可能な仮想リストでは、クリックした行を選んでから実行処理を呼びます。独自にジェスチャーを処理する場合は `pointer: false` を指定します。検索欄にフォーカスを残す場合は、一覧に固定の `id` と `pointer: true` を指定します。表示するデータを入れ替えたら件数が同じでも `viewport.fit(count, viewport.rows)` を呼びます。

## 文字幅と入力の確認

旧候補版で `Wrap` の列挙値をすべて分岐していた場合は、Zig の `.prose`、Rust の `Wrap::Prose` を追加します。[禁則処理を加えた折り返し](DOCUMENT.ja.md#句読点や括弧の位置を整える)は明示的に選んだときに有効です。既存モードの値は変わりません。利用前にネイティブライブラリまたは Wasm を更新してください。

- [文字幅と編集単位](TEXT-WIDTH.md) が変わる場合があります。例えば分解形の `한` は 1.2.0 の 4 列から 2 列になり、元の UTF-8 は 9 バイトのままです。行の折り返し、カーソル位置、削除範囲を再確認してください。
- `Glyph.extra` を自分で復号するときは、`ui.unicode.unpack(token)` を `ui.unicode.expand(token)` に変更します。最大 3 個のスカラー値を順に読み、末尾の 0 を除きます。従来の `unpack` は 3 個の値を含むトークンに対して U+FFFD を返します。`ui.unicode.max_glyph_bytes` は 28 から 40 に増えました。
- 新しい [Picker](TEXT-SEARCH.md) は Unicode 17.0.0 の単純ケースフォールディングで連続する部分文字列を探します。`afé` は `CAFÉ` に一致します。正規化や複数文字への展開は行わず、`STRASSE` は `Straße` に一致しません。確定時の番号は絞り込み前の配列に対応します。
- 独自の入力欄ではフォーカス中の描画時に `canvas.setTextCursor(x, y)` で [IME の表示位置](IME.md) を指定できます。カーソルだけの移動でも ANSI 出力が生じます。[TextArea](TEXTAREA.md) には貼り付けの開始から終了までを同じ入力欄に渡してください。
- [Jobs](../examples/jobs.zig) は `--tsv` で見出しなしの ID・名前・状態を標準入力から受け取ります。Node の `tidal session` では `--preview-max 640x480` のように画像プレビューの上限を指定できます。

---

## 旧版 1.2.0 への移行

1.1.0 または 1.0.2 の利用者向けです。導入後は [パッケージ試験](../tests/packages.sh) と [7 件の回帰試験](../tests/consumer.mjs) を参考に、アプリ固有の操作を確認してください。

## パッケージと型

- コア、React、Solid の旧版はコアの版を完全一致で指定していました。利用中の組を同時に 1.2.0 に上げます。新アダプターのコア要件は `^1.2.0` で、React は `~19.2.0`、Solid は `~1.9.0` です。例は [React](../bindings/react/README.md) と [Solid](../bindings/solid/README.md) にあります。
- 1.0.2 から移行する場合、`Record<ImageMode, string>` など網羅的な型に `sixel` を追加してください。`ImageStats` の入力で `reused` は省略できます。デッキから読む `deck.stats.reused` は常に数値です。保存済みの `ImageStats` から読むコードは `stats.reused ?? 0` とします。
- `Tree` を自前で全件分岐するコードには新しい `"view"` を追加します。`Focus` は覆われたボタンを操作対象から外します。独自の非同期処理で画面を差し替える場合は、必要に応じて次の描画まで `focus.invalidate()` で古い入力先を無効にします。
- C と Wasm の ABI は 1 のままです。新しい `tidal_snapshot` と `tidal_pixels_load_png_status` を使う場合は新しいバイナリが必要です。C ヘッダー、共有ライブラリ、各言語のラッパーを同じ配布物から揃えます。Zig の対応版は 0.14.1 です。

## 画像付き履歴

`tidal session --events` は既定で撮影ごとに参照を分けます。最新画像を古い行にも表示する監視用途は `--live-images` を明示してください。`tidal review` と `image: 1` だけを渡す低レベルの SessionView では引き続きライブ参照を使えます。履歴を固定する場合は `captures.reserve(1)` の `image` と `imageKey` を一緒に記録します。

更新可能な単一ファイルを長時間の記録にすると、読み取る前に次の画像に変わることがあります。元の PNG を保存し、レコードに `imageSHA256` を記録する方法は [撮影の固定と失効](CAPTURES.md) を参照してください。失効した画像は別の撮影で補いません。SHA-256 は内容を照合するために使います。

## 画面の更新と終了

- `delta` の累積が本文上限に達すると、新しい末尾を保持し、先頭から除いた UTF-8 バイト数を `omittedBytes` で返します。単独の過大な `text` など、入力自体の上限は引き続き検査します。追従表示は最後に更新した項目を選びます。挿入順の末尾は `log.at(-1)` で取れます。
- 選択のコピーと折りたたみは直近の描画結果を基準にします。`N` と `P` は同じ項目内の検索結果も移動します。差分の大きな行番号を下位 5 桁に丸めません。
- Node の `runApp` は既定で Linux の実端末に独立したノンブロッキング出力を試します。標準出力をラップするアプリは `terminalOutput: "stream"` を指定できます。`interruptPaste` は既定で無効です。同梱の対話 CLI では貼り付けが途切れた後、500 ms 以上の無通信に続く単独の Ctrl+C で中断できます。
- Zig のスタンドアロン動作と POSIX シグナル処理は明示的に選択できます。[対応環境](PLATFORMS.md) と [終了時の注意点](SAFETY.md) を確認してください。受信側が停止している場合、入力属性を戻しても画面を復元する命令は届かないことがあります。
