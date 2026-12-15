# 手元の SDK から使い方を探す

[English](MANUAL.md) · [実装](../tools/help.mjs) · [画面のテスト](../tests/manual.test.mjs) · [端末のテスト](../tests/manual_pty.py)

関数の使い方を調べたり、読みたい節だけを取り出したりできます。リポジトリまたは展開したフル SDK で Node.js 20 以上を使います。追加のインストールは不要です。起動時に手元の Markdown を読み込むため、ドキュメントを編集中でも結果を確認できます。

```sh
node tools/help.mjs python pick_many
```

<picture>
  <source media="(max-width: 700px)" srcset="manual-narrow.png">
  <img src="manual.png" alt="Python のコードで pick_many を強調表示しています。横幅があるときは英語と日本語の検索結果を左に並べます。">
</picture>

`/` を押して、`zig scatter`、`go TextArea`、`ja 折り返し` などを入力します。空白で区切った語がすべて一致する節を探します。プログラミング言語名でその言語のガイドや作例に絞り込めます。`ja` と `en` は文書の言語を指定します。ファイル名から分からない場合は本文から推定します。大文字と小文字、全角と半角を区別しません。本文に語がなくても、見出しやファイル名、ガイド名で一致することがあります。

| 目的 | 操作 |
| --- | --- |
| 節を選ぶ | ↑ ↓ または一覧をクリック。検索中は Enter で確定、Esc で取り消し。 |
| 読み進める | PgUp、PgDn、j、k、Home、End またはホイール |
| 本文中の一致箇所をたどる | n と N。本文で見つかった最長の検索語を追います。 |
| ローカルのガイドを開く | Tab または Shift+Tab でリンクを選び、Enter で移動。クリックでも開けます。← で戻ります。 |
| 節を取り出す | p で端末を元に戻してから Markdown を標準出力に書き出します。 |
| 何も出力せず終了する | 閲覧中に q |

72 列未満では一覧と本文が切り替わります。28 列 × 7 行に満たない場合は、端末を広げるまで読んでいた位置を覚えておきます。開けるのは検索対象に含まれるローカルの節です。画面では Markdown の一部を簡略化し、長いコード行を折り返します。元の改行を保ってコードをコピーするには、節を書き出します。

## コマンドを組み合わせる

```sh
node tools/help.mjs --list rust clipboard
node tools/help.mjs --json go TextArea
node tools/help.mjs --print python pick_many
node tools/help.mjs --pick zig scatter | wc -l
node tools/help.mjs --snapshot 42 12 python pick_many
```

- 標準入力と標準出力のどちらかが端末以外なら、既定は `--list` です。`パス:行番号` と見出しをタブ区切りで表示します。`--json` は `file`、1 始まりの `line`、`title`、`lang` を返します。
- `--print` は先頭の検索結果を見出しから次の見出しの直前まで取り出します。改行は LF に統一し、端末制御文字は取り除きます。ハイフンから始まる語を探すには `--print -- --wrap` と書きます。
- `--pick` は標準入力と標準エラー出力を端末に使います。`p` で決めるまで標準出力は空です。上の例は選んだ節の行数を数えます。
- `--snapshot` は指定サイズの画面をプレーンテキストとして出力します。CI でも使えます。
- `--list`、`--json`、`--print` で一致する節がなければ終了コードは 1、引数の誤りは 2 です。検索語は 1 行、UTF-8 で合計 512 バイトまでです。

このソース版では、拡張子を除いたガイド名で検索できます。単語を空白で区切って `ja readable labels` と入力しても構いません。`ja js flow` なら JavaScript の API 表が開きます。コマンドは入力した語が同じ行に順番に並ぶ例を優先します。`./tidal inspect --check` のようにプロジェクト名を省けます。npm のコマンドと区別するには、先頭の `./` を残してください。

```sh
node tools/help.mjs --print ja ./tidal inspect --check
node tools/help.mjs --list en ./tidal dev --fit
```

このソース版では、検索結果の位置を指定して同じ節を開けます。次の例では Go の検索結果の 2 件目を取り出し、続いて Markdown のリンク先を開きます。v2.0.0 の SDK にはまだこの機能がありません。

```sh
ref=$(node tools/help.mjs --list go TextArea | sed -n '2p' | cut -f1)
test -n "$ref" && node tools/help.mjs --print "$ref"
node tools/help.mjs --print 'docs/DOCTOR.ja.md#問題の解決'
```

JSON の結果なら `file` と `line` を `:` でつなぎます。閲覧中は `/` を押し、位置を貼り付けて Enter を押します。パスの大文字と小文字は区別されます。開けるのは検索対象の節だけです。行番号には見出しの行を指定します。編集で位置が変わったら `--list` で探し直してください。

## 自分のアプリで文書を表示する

[本文の処理](../tools/manual/article.mjs)は Markdown を UTF-8 のバイト範囲に変換し、スタイルとリンクのタグを付けます。[移動の処理](../tools/manual/reader.mjs)はリサイズ前後で元のバイト位置を保ちます。検索結果を表示した直後は一致箇所を追い、自分でスクロールした後は読んでいる位置を優先します。[画面の実装](../tools/manual/view.mjs)では[列ごとの幅](ARRANGE.ja.md)と[キーの案内](HINTS.ja.md)を端末の幅に合わせています。折り返しとリンク位置の計算は[長文の扱い](DOCUMENT.ja.md)を参照してください。

## ブラウザーで読む

[単体の HTML ガイド](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0-Guide.html)をダウンロードし、JavaScript が使えるブラウザーで開きます。通信なしで記事、作例、画像を参照できます。**/** または **Ctrl/⌘ K** で検索し、矢印と Enter で目的の節に移動します。Esc で検索を閉じます。訳文のあるページは日英の切り替えができます。手元で編集した内容を検索する場合は端末版を使ってください。

**端末の表示を比較** から、同じ作例を狭い画面で開いたときや、色数、描画方式を変えたときの違いを確認できます。画像を開いてもう一度選ぶと原寸で表示します。**保存** で元ファイルを取り出せます。別の HTML として開いて操作できるデモも 4 本あります。↗ 付きのリンクは外部サイトを開きます。[再生成の手順](MANUAL.md#read-the-guide-in-a-browser)

### ソース版の画面から実装を開く

ソース版の **端末の表示を比較** で **Files → 配置検査** を選ぶと、ファイル名の表示に 4 セル足りない場所を確認できます。**実装** は配置を記録するコードを開きます。**Sheet → 全文** で **手順** を押すと、選択範囲を残してメモを探す節に移動します。ブラウザーの「戻る」で元の画面に戻れます。別の端末に同じガイドがあれば、アドレスの `#` 以降を移して同じ表示と言語を選べます。

公開済みの v2.0.0 HTML に Files、Preferences、Sheet の検索は含まれません。ソース版を手元で作るには Pandoc と Python の lxml を用意し、信頼できるリポジトリのルートで実行します。

```sh
git archive --format=tar.gz --prefix=tidal-kit/ -o source.tar.gz HEAD
python3 -I tools/guide/build.py source.tar.gz Guide.html --checkout
```

`--checkout` を付けると、元のコミットをヘッダーに表示します。未コミットの編集はアーカイブに入りません。
