# 手元の端末で配布版を検査する

信頼できる ZIP を展開し、`tidal-kit` で 64 ビット版の Python 3.9 以降を使います。Linux x64、Linux arm64、macOS arm64、Windows x64 が対象です。各環境で配布済みの実行ファイルとライブラリを使用します。

```sh
python -I tools/host_check.py
```

標準出力には JSON だけが出ます。ファイルに保存するときは次のように新しい名前を指定してください。既存のファイルは上書きしません。Python の起動コマンドは環境に応じて `python3` または `py -3` に置き換えられます。

```sh
python -I tools/host_check.py --out ../tidal-host.json
```

[検査スクリプト](../tools/host_check.py) はインストール、ダウンロード、結果の送信を行いません。コンパイルと編集操作には一時ディレクトリを使います。検査のために展開先への書き込み権限を与える必要はありません。

## 公開版の結果と照合する

[検証記録の ZIP](https://github.com/Aero123421/tidal-kit/releases/download/v2.0.0/TidalKit-2.0.0-validation.zip) を `tidal-kit` と同じ階層の `validation` に展開します。`tidal-kit` から次を実行すると、手元のマニフェストに対して 4 環境の報告がそろい、全項目に合格しているか判定できます。

```sh
python -I tools/host_check.py --compare ../validation/linux-x64.json ../validation/linux-arm64.json ../validation/macos-arm64.json ../validation/windows-x64.json --require-all
```

`revision.txt` にコミット、`sdk.sha256` に配布アーカイブのハッシュ、`rebuild.json` にビルド結果との照合、`runtime-libraries.json` に実行ファイルと共有ライブラリの直接の依存先を記録しています。

## 何を試すか

| 項目 | 検査内容 | 必要なもの |
| --- | --- | --- |
| `manifest` | [照合処理](../tools/verify.py) で `SHA256SUMS` の全項目を照合 | Python |
| `native` | 描画、差分、RGB24、PNG 復号、Studio のフレーム出力、ログ集計サンプル（logs） の単発実行 | 対応 OS の配布バイナリ |
| `console` | [専用の擬似端末または Win32 コンソール](../tests/platform_console.py) で日本語・絵文字の保存、終了、設定の復帰 | 対応 OS のコンソール機能 |
| `compat` | [C11 の型と定数、ネイティブの関数、Wasm へのリンク、JavaScript の公開 API](../tests/compat.py) | Node.js 20 以降、Zig 0.14.1 |
| `session` | [セッションの例](../examples/session.mjs) で同梱 PNG を読み、サンプルと画像セルを含む画面を非対話で描画 | Node.js 20 以降 |

照合に失敗すると残りの検査を実行しません。`manifest_sha256` は展開した `SHA256SUMS` 自体の SHA-256 です。異なる端末の結果を比較する際はこの値を照合してください。ZIP 本体のチェックサムは別途確認します。配布元の真正性を保証する署名機能はありません。

`node` と `zig` は PATH 上から探します。Zig は `python -I -m ziglang version` が使える環境でも検出できます。Python の隔離モードではユーザー専用のパッケージが見えないことがあります。ツールが見つからない項目は `skipped`、実行してエラーになった項目は `fail` です。検出したツールのバージョンが取得できない場合は `null` と記録します。

## 結果の読み方

| 最上位の `status` | 終了コード | 意味 |
| --- | --- | --- |
| `pass` | 0 | 5 項目に合格 |
| `partial` | 0 | 必須項目は合格。任意ツールがなく一部を省略 |
| `fail` | 1 | 検査の失敗、または対象外の OS・CPU |

5 項目すべてを必須にするには `python -I tools/host_check.py --require-all` を実行します。`partial` の JSON はそのままで、終了コードが 1 になります。配布前の CI でもこの指定を使用します。引数、出力先や一時領域のエラーでは終了コード 2 を返します。

記録には OS、CPU、実行環境のバージョン、マニフェストのハッシュ、各項目の成否と失敗時の終了コードまたは理由が入ります。コンピューター名、ファイルパス、環境変数、子プロセスのログは含みません。原因を調べるときは [互換性テスト](COMPATIBILITY.md) の該当項目を個別に実行してください。実際の IME や端末の画像表示は [Windows の手動確認](WINDOWS-QA.md) や [プラットフォーム別の確認](PLATFORMS.md) を使います。

## 複数の環境を照合する

各マシンで同じ ZIP を展開し、`--out` で対象ごとに 1 件ずつ保存します。たとえば Linux x64 では次のように実行します。

```sh
python3 -I tools/host_check.py --require-all --out ../linux-x64.json
```

各 JSON を 1 台のマシンに集め、展開した `tidal-kit` ディレクトリと同じ階層に置きます。`tidal-kit` の中で次のコマンドを実行します。

```sh
python3 -I tools/host_check.py --compare ../linux-x64.json ../macos-arm64.json
```

マニフェストに載るすべてのファイルを再検査し、各 JSON に記録されたマニフェストのハッシュ、OS と CPU、5 項目の結果と総合判定を照合します。サンプルは起動しません。この例では Linux arm64 と Windows x64 が `missing` になり、2 件とも合格しても総合判定は `partial` です。

4 環境そろったら、残り 2 件のファイル名と `--require-all` を追加すると、全 20 項目に合格したときだけ終了コード 0 が返ります。検査の失敗は 1、対象の重複、別のマニフェスト、判定の矛盾は 2 です。結果の送信元は別途確認してください。
