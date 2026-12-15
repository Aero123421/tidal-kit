# ストリーミング中のアシスタントの提案を確認する

[English](APPROVALS.md) · [セッション表示](SESSION.md)

リポジトリのルートで Node.js 20 以降を使って[サンプル](../examples/approvals.mjs)を起動します。カレンダーの見出しを英語と日本語で変更する例です。外部モデルやアカウント、ネットワークは不要です。出力するのは判定だけです。イベント内のパスを開いたり、ファイルを編集したり、提案を実行したりすることはありません。

```sh
node examples/approvals.mjs > decisions.jsonl
```

既存の出力ファイルはシェルが上書きするので、実行ごとに新しい保存先を指定してください。対話時は標準エラー出力に画面を描き、標準出力はリダイレクトします。判定せずに画面をテキストで確認するには `node examples/approvals.mjs --snapshot 100 18` を実行します。

<picture>
  <source media="(max-width: 700px)" srcset="approvals-narrow.png">
  <img src="approvals.png" alt="入力が終了した後も、日本語の見出しを短くする提案 edit-18 が確認を待っている。">
</picture>

**→** で 2 件目の提案を開きます。**Input ended** と表示された後も、提案ごとに判断できます。36 列 × 11 行では[提案だけを表示](approvals-narrow.png)します。**D** を押して[確認画面の ID](approvals-confirm.png) を見てください。**Esc** で出力せずに提案へ戻れます。

## 1 件ずつ確認する

- **← / →** で提案を切り替えます。新しい提案が届いても選択は変わりません。
- **↑ / ↓** でスクロール、**Page Up / Page Down** でページを移動します。末尾まで読むと **A** で許可を選べます。**D** での拒否は途中でも選べます。
- 確認表示が出てから **Enter** で確定、**Esc** で取り消します。画面サイズの変更や端末からのフォーカス変更通知でも確認を取り消します。
- **Tab** で履歴に移ります。**/** で検索、**Enter** でツールの詳細表示、**End** で追従再開です。検索入力中は **Esc** で抜けてから **Tab** で提案に戻ります。
- 検索入力中を除き **Q** で終了します。保留中の提案には何も出力しません。

幅 96 桁以上では履歴と提案を並べます。36～95 桁では Tab で画面を切り替えます。36 桁未満または 11 行未満では判定できません。

## 自分のプログラムと接続する

```sh
node examples/approvals.mjs --events examples/approvals/sample.jsonl > from-file.jsonl
cat examples/approvals/sample.jsonl | node examples/approvals.mjs --events - > from-pipe.jsonl
```

ファイルは末尾まで 1 回読みます。逐次受信する場合は `cat` を 1 行ごとに出力をフラッシュするプログラムに置き換えます。対話型パイプには Unix の制御端末 `/dev/tty` が必要です。起動時にキーボードを UI に割り当て、イベントをファイル記述子 3 で渡します。端末なしで標準入力を試すには `--events - --snapshot 40 14` を使います。

UTF-8 の JSON オブジェクトを 1 行ずつ送ります。最終行にも LF を付けます。[通常の履歴](SESSION.md)には `id`、`agent`、`title`、`kind`、`state`、`text`、`delta` を使えます。提案と撤回には下記のフィールドだけを指定します。

```jsonl
{"id":"msg","agent":"Editor","text":"見出しを確認中です。","state":"running"}
{"id":"msg","delta":" 2 件の提案があります。","state":"done"}
{"type":"request","id":"en-1","action":"英語の見出しを短くする","text":"- Your next appointment\n+ Next visit"}
{"type":"request","id":"ja-1","action":"見出しを訳す","text":"+ 次回の予約"}
{"type":"withdraw","id":"ja-1"}
```

提案 ID は履歴 ID と独立しています。半角英数字、ピリオド、下線、ハイフンの 1～24 文字を使い、実行中に再利用しないでください。変更する際は撤回後に新しい ID で送ります。`action` と `text` はそれぞれ UTF-16 で最大 160、16,384 コード単位です。空白のみの文字列、LF 以外の制御文字、双方向制御文字、Unicode の行区切りと段落区切りは使えません。

不正な入力、提案 ID の重複、未知の ID の撤回、LF を除く 1 行が 128 KiB 超、保留 64 件超、提案 ID 累計 4,096 件超のいずれかで読み取りを停止します。履歴から古い項目が消えても提案は残ります。確定済みの ID に撤回が届いても出力しません。

最初の提案で **A** を選んで確定すると、入力が続いていてもすぐに次の 1 行を出力します。

```jsonl
{"id":"en-1","decision":"allow"}
```

拒否は `"deny"` です。送信元で各 ID と表示した内容を対応付け、保留中であることと権限を確認し、判定を一度だけ使ってください。無効になった判定や未回答の提案は実行しません。判定は次回起動時に引き継ぎません。終了コードは入力終了かつ保留なしなら 0、途中終了または保留ありなら 2、エラーなら 1 です。出力済みの行は残ります。

`node --test examples/approvals/review.test.mjs` で入力、判定、描画を検証できます。Linux では `python3 examples/approvals/terminal_test.py` でパイプを開いたままの判定出力と端末の復元も確認できます。
