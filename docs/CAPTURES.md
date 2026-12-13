# 画像を履歴に結び付ける

Session には、読み取った画像を固定する使い方と、同じスロットを更新し続ける使い方があります。ブラウザの操作記録やリグレッションテストには前者を使います。

| 用途 | 実行例 | 同じパスを差し替えて次の行に `image: 1` を送ると |
| --- | --- | --- |
| 履歴の確認 | `node bindings/js/cli.js session --events run.jsonl screen.png` | 読み込み済みの行には元の画像が残る。新しい行には新しい撮影 ID が付く |
| 最新状態の監視 | `node bindings/js/cli.js session --events run.jsonl --live-images screen.png` | 過去の行を選択中でも、同じ番号を参照する全行が更新される。画像名の前に `Live` と表示 |

ファイルの変更だけでは再読み込みしません。対応する行を LF 付きで追記してください。CLI が開く画像は起動時に指定した最大 12 個のパスに限ります。ログが指定できるのは 1 始まりの番号です。ログ中の `imageKey` は無視します。番号やハッシュが不正なときは、添付を外し、他のフィールドが有効なら本文と実行状態を保持します。

## 生成側で PNG を特定する

PNG を書き終えてから、**元の PNG 全体**の SHA-256 を 64 桁の 16 進数で `imageSHA256` に記録します。次の例は同梱画像で試せます。空の作業場所にログを用意して実行してください。

```sh
node --input-type=module <<'JS'
import {readFile, appendFile} from "node:fs/promises";
import {createHash} from "node:crypto";

const png = await readFile("examples/review/desktop.png");
const row = {
  id: "browser-01", agent: "Browser", title: "Desktop", image: 1,
  imageSHA256: createHash("sha256").update(png).digest("hex"),
};
await appendFile("run.jsonl", JSON.stringify(row) + "\n");
JS
node bindings/js/cli.js session --events run.jsonl examples/review/desktop.png
```

既定モードでは、画像ワーカーが復号前に全桁を照合します。別の撮影 ID に同じ PNG の縮小画像が残っていれば、受け取ったバイトを照合してから[縮小画像を再利用](SESSION-PERFORMANCE.md#repeated-screenshots)します。履歴と容量の管理は撮影ごとに独立しています。画面の `#` に続く 8 桁は識別用の短縮表示です。`--live-images` は意図的に最新のファイルを読むので `imageSHA256` を使用しません。イベント指定なしのサンプルもライブ表示です。

- **別の時点を残す**には、異なる `id` を使うか、`id` を省略して新しい行を作ります。同じ `id` に `image` を指定するとその項目自体が更新されます。`image` を省いた差分は撮影 ID を保持し、`image: null` はその項目の画像を外します。
- **ログが追いつかない場合**、同じ番号の未読画像が複数あれば最新の要求を残し、中間の画像は `Capture expired` と表示します。ログの本文は別に処理されます。読み込み中の `Capture pending` は確定した画像を意味しません。
- **ハッシュのないイベント**では、読み取れた PNG のハッシュを初回の読み込み時に固定します。ログの観測時点より更新日時が新しい PNG は採用しません。時刻の精度やファイルのコピー方法によっては、撮影時の状態を復元できません。厳密な照合には生成側のハッシュと原本の保存が必要です。
- **R キー**は、固定済みの画像を変更しません。画像がキャッシュから消えてもハッシュが残っていれば、指定済みのパスから同じ内容だけを復元できます。不一致なら `Capture expired (SHA-256 mismatch)` と表示します。ライブ表示では R で最新のファイルを読みます。
- **追従中**に選択中の項目が画像を持たないときは、直近の画像に `Recent` が付きます。履歴を読み返している間は、選択中の項目に紐付いた画像だけを表示します。

## ホストに組み込む

`CaptureStore` は撮影 ID とハッシュを管理します。元の PNG を残す期間と場所はホストが決めます。次の例では作業中のプログラムが保持する `png` と、生成時の `sha256` を渡します。

```js
import {ImageDeck} from "tidal-kit/attachments";
import {CaptureStore} from "tidal-kit/captures";
import {SessionView, Transcript} from "tidal-kit/session";

const deck = await ImageDeck.create({maxVisible: 1, maxBytes: 16 * 1024 * 1024});
const captures = new CaptureStore(deck, {maxEntries: 4096});
const log = new Transcript();
const view = new SessionView(log, {
  deck,
  imageStatus: (_slot, key) => key ? captures.status(key) : undefined,
});

async function addCapture(png, sha256, redraw) {
  const ref = captures.reserve(1, {sha256});
  log.push({agent: "Browser", title: "Desktop", ...ref});
  redraw();
  try {
    return await captures.loadPNG(ref.imageKey, png);
  } finally {
    redraw();
  }
}
```

`runApp` の `overlay` に同じ `deck` を渡し、終了時に `await deck.destroy()` を呼んでください。読み込み前のファイル取得に失敗したら `captures.expire(ref.imageKey, "PNG unavailable")` で待機を解きます。`loadPNG` は確定時に `true`、失効・重複・ハッシュ不一致時に `false` を返し、復号エラーは例外で通知します。例外時にも表示用の状態を保存します。

`captures.info(key)` で `pending`、`ready`、`expired`、`unavailable` の状態とハッシュを確認できます。メタデータが消えたキーには `undefined` を返し、`status(key)` は期限切れの表示になります。`remove(key)` と `clear()` は対応するサムネイルも破棄します。撮影 ID は実行中の参照です。再起動後の復元にはホストが保存したハッシュと原本を使い、新たに `reserve` してください。

## 多数の画像を扱うとき

CLI は元の PNG を蓄積しません。撮影データの管理情報は最大 4,096 件、縮小した RGB は最大 12 件かつ合計 16 MiB です。これらの上限にワーカーや端末出力用の領域は含みません。画像は 1 件ずつ処理し、読み出し待ちは各スロット 1 件までです。ログは独立して読みます。次の確認までの待ち時間は未読分がある間は 1 ms、変更直後は 16 ms、アイドル時には最大 150 ms です。描画は最大 30 fps で、全中間フレームの表示は保証しません。

ホストから `loadPNG` を並列に呼ぶと、ImageDeck の待機枠では新しい要求が古い要求に取って代わります。全件の復号が必要なら、原本を保管し、1 件ずつ `await` してください。大量の画像を閲覧するアプリでは、原本とハッシュを保存して表示対象だけを読み込めます。期限切れでもハッシュが残っていれば `captures.loadPNG(key, originalBytes)` で照合して復元できます。

[Session の操作](SESSION.md) · [画像の表示方式](ATTACHMENTS.md) · [型定義](../bindings/js/captures.d.ts) · [実装例](../bindings/js/session-starter.js)
