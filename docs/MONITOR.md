# Tidal Monitor

端末内に CPU とメモリの推移を描く、読み取り専用のシステムモニターです。ホストの集計値とモニター自身の CPU 時間・最大常駐メモリを取得します。他プロセスの名前・引数・環境変数、ホスト名、ユーザー名は取得しません。外部コマンドやネットワークは使いません。

## 起動

```sh
zig build monitor -Doptimize=ReleaseSafe
zig build monitor -- --once
```

`--once` は約 250 ms 間隔で 2 回測定し、取得できた項目だけを `key=value` 形式で標準出力に書いて終了します。単位はキー名で確認できます。標準入力または標準出力が端末でないときもこの形式になります。ANSI 制御文字は含みません。

対話画面は最小 42 列 × 14 行です。推奨は 100 列 × 30 行以上。狭い画面ではグラフと主要な数値を優先します。論理 CPU の一覧は Tab キーで開けます。

| 操作 | 動作 |
| --- | --- |
| Tab | 概要と論理 CPU の一覧を切り替える |
| ↑ ↓、← →、Page Up / Page Down、ホイール | 論理 CPU のページを移動する |
| Home / End | 最初・最後のページへ移動する |
| S | 論理 CPU を番号順または使用率の高い順にする |
| A | 縦軸を自動調整または 0～100% 固定にする |
| + / - | 更新間隔を短くする・長くする。0.5、1、2、5 秒の 4 段階 |
| Space | 一時停止・再開 |
| R | 記録した履歴を消去する |
| Q、Esc、Ctrl+C | 終了する |

## 数値の読み方

- CPU は前回からの非アイドル時間の割合です。初回や再開直後、カウンターがリセットされたときに比較できない値は「—」と表示します。取得できない項目を 0 に置き換えません。
- グラフは最新 120 回の観測点を等間隔に並べます。更新間隔を途中で変えると横軸の 1 目盛りが表す秒数も変わります。上部の peak はこの範囲の最大値です。自動調整はグラフごとに独立し、最大値を 10% 刻みで切り上げます。下部で軸の範囲を確認できます。
- 論理 CPU のバーは常に 0～100% 固定です。縦に余裕があると、各バーの下にも直近最大 48 回の履歴を表示します。論理 CPU 番号は 0～255 が対象です。合計 CPU 使用率には OS が返した全体値を使います。
- Load は過去 1 分・5 分・15 分の負荷平均です。CPU 使用率とは別の指標です。RAM と Swap は使用量 / 総量、Avail は利用可能メモリを GiB で表示します。
- Self CPU はモニター自身の CPU 時間を実経過時間で割り、論理 CPU 1 個を 100% とした値です。Self max は OS が返した自身の最大 RSS です。Linux の実行環境によっては起動直前のプロセスイメージのピークも含みます。
- 収集は画面更新と連動します。フォーカス通知を受けた場合は非アクティブ時に休止します。一般的なアニメーションの抑制設定にかかわらず定期測定を行うため、明示的な休止には Space を使用してください。

## OS ごとの取得元と制約

| OS | 取得元 | 制約 |
| --- | --- | --- |
| Linux | /proc/stat、/proc/meminfo、/proc/loadavg、/proc/uptime、getrusage | iowait はアイドル扱い。RAM 使用量は MemTotal から MemAvailable を引いた値です。コンテナ環境ではホスト側の値が見える場合があります。/proc/stat の読み取りは先頭 128 KiB までです。 |
| macOS | Mach の CPU 時間・仮想メモリ統計、sysctl、getloadavg、getrusage | RAM は空きページと非アクティブページを利用可能とみなした概算です。アクティビティモニタと定義が異なります。 |
| Windows | GetSystemTimes、GlobalMemoryStatusEx、GetTickCount64、GetProcessTimes | 論理 CPU 別の値、Load、Swap、最大 RSS は未対応です。多数の CPU がある環境での集計範囲はプロセッサグループに依存します。 |

macOS arm64 と Windows x86-64 はクロスビルドで確認しました。実行検証は Linux x86-64 です。

## 独自の画面に組み込む

Zig モジュールで `const ui = @import("tidal");` を宣言します。`ui.metrics.Reading.sample()` を呼ぶと、その時点の集計値が返ります。バックグラウンドでの取得処理はありません。Linux の収集関数は作業用に約 128 KiB のスタックを使います。

```zig
const before = ui.metrics.Reading.sample();
std.time.sleep(500 * std.time.ns_per_ms);
const after = ui.metrics.Reading.sample();
if (before.cpu != null and after.cpu != null) {
    if (after.cpu.?.busy(before.cpu.?)) |fraction| {
        _ = canvas.print(0, 0, "CPU  {d:.1}%", .{fraction * 100}, .{});
    }
}
```

アプリ内ではイベントループを止めずに、描画コールバックの経過秒数から測定タイミングを決めます。実装は [monitor.zig](../examples/monitor.zig)、収集コードは [metrics.zig](../src/metrics.zig) にあります。
