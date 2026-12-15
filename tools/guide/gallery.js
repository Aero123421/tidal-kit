"use strict";

// Keep the guide, implementation and the action visible in each capture together.
function galleryExamples() {
  const labels = {
    wide: t("Wide", "左右"), cells: t("Cells", "文字セル"), narrow: t("Narrow", "狭い幅"),
    mono: t("Monochrome", "単色"), indexed: t("256 colors", "256 色"), sixel: "SIXEL",
    difference: t("Difference", "差分"), help: t("Help", "ヘルプ"),
    list: t("List", "一覧"), preview: t("Preview", "本文"), paper: "Paper",
    layout: t("Layout", "配置検査"), edit: t("Edit", "編集"), confirm: t("Confirm", "確認"),
    keys: t("Keys", "操作一覧"), find: t("Find", "検索"), detail: t("Full cell", "全文"),
    default: t("Default", "標準")
  };
  const files = "examples/files_view.zig";
  const sheet = "examples/sheet_view.zig";
  const search = t("find-a-note-without-losing-a-selection", "選択範囲を残してメモを探す");
  function example(key, name, guide, source, views, compact) {
    const options = views.map(([id, note, override = {}]) => {
      const suffix = id === "default" ? "" : "-" + id;
      return {
        id, label: labels[id], note, source, guide, image: key + suffix, ...override
      };
    });
    return { key, name, options, compact };
  }

  return [
    example("inspect", "Inspect", "INSPECT", "examples/inspect.zig", [
      ["default", t("Drag the divider to compare the two trails at the same point.", "境界線を動かして、同じ地点で遊歩道の位置を比べます。")],
      ["cells", t("The divider and color readings still work with terminal cells.", "文字セルでも、境界線の両側の色を読み取れます。")],
      ["narrow", t("The map shrinks around the point under the probe.", "画面を狭めても、境界線上の測定点は同じです。")],
      ["sixel", t("In xterm, the map uses SIXEL and the shortcuts remain text.", "xterm では地図を SIXEL で描き、キーの案内は文字で表示します。")],
      ["difference", t("Press d to highlight the 16,735 changed pixels.", "d で変化した 16,735 ピクセルを強調します。")],
      ["help", t("Open the key guide without leaving the map.", "地図を開いたまま、キーの一覧を表示します。")]
    ], "narrow"),
    example("files", "Files", "FILES", files, [
      ["wide", t("Move through src to read design.zig beside the file list.", "src で design.zig を選び、一覧の横で内容を読みます。"), { image: "files" }],
      ["list", t("At 56 columns the list has the full width. Tab opens the selected file.", "56 列では一覧を画面いっぱいに表示します。Tab で選んだファイルの本文を開きます。")],
      ["preview", t("Read design.zig, then press Enter to return its path.", "design.zig を読み、Enter でパスを返します。")],
      ["paper", t("Use `--theme paper` for a light background and `--density spacious` for more horizontal spacing.", "`--theme paper` で背景を明るくし、`--density spacious` で横方向の間隔を広げます。")],
      ["layout", t("The filename needs 31 cells. Its label has 27. Inspect the missing four without opening the file.", "ファイル名は 31 セル、表示枠は 27 セル。ファイルを開かずに、足りない 4 セルを調べます。"),
        { image: "layout-viewer", guide: "LAYOUT-INSPECTION", source: "examples/files_layout.zig" }]
    ], "list"),
    example("preferences", "Preferences", "PREFERENCES", "examples/preferences.zig", [
      ["edit", t("Edit the name and daily digest in a 24 × 6 pane.", "24 列 6 行で氏名と日次メールの設定を編集します。")],
      ["confirm", t("Ctrl+S opens with Back focused. Press → twice to select Print.", "Ctrl+S で開くと最初は「戻る」。→ を 2 回押すと「出力」に移ります。")],
      ["keys", t("F1 lists the dialog keys. Esc returns to the same choice.", "F1 で確認画面の操作一覧を開き、Esc で元の選択に戻ります。")]
    ].map(([id, note]) => [id, note, { image: "preferences-" + language + "-" + id }])),
    example("sheet", "Sheet", "SHEET", sheet, [
      ["default", t("Follow daylight hours across the year in Reykjavík.", "レイキャビクの日照時間を月ごとに追います。")],
      ["cells", t("The shape of the year is drawn with Braille characters.", "点字で 1 年間の日照時間の変化を描きます。")],
      ["narrow", t("Move between months in a narrow pane.", "狭いペインで表示する月を移動します。")],
      ["mono", t("Read the selected month without relying on color.", "色がなくても選択中の月が分かります。")],
      ["find", t("Search stops.csv for entrance. Space opens the whole note in D5.", "stops.csv で entrance を検索。Space で D5 の全文を開きます。"),
        { image: "sheet-find-narrow", section: search }],
      ["detail", t("Esc returns to the matches. A second Esc restores your previous range.", "Esc で検索結果へ戻り、もう一度 Esc で元の選択範囲に戻ります。"),
        { image: "sheet-find-detail", section: search }]
    ], "narrow"),
    example("plot", "Plot", "PLOT", "examples/plot_paint.zig", [
      ["default", t("The probe is at 502 nm, near the peak of the green curve.", "緑の曲線が頂点に近づく 502 nm に測定線を置いています。")],
      ["cells", t("Compare the same three spectra drawn with terminal cells.", "同じ 3 本のスペクトルを文字セルで比較します。")],
      ["narrow", t("Press + to zoom around 502 nm in 57 columns.", "57 列の画面で + を押し、502 nm の周辺を拡大します。")],
      ["sixel", t("xterm displays the curves in SIXEL under a text readout.", "xterm では測定値の下に SIXEL で曲線を描きます。")]
    ], "narrow"),
    example("quiet-hours", "Quiet Hours", "QUIET-HOURS", "examples/quiet-hours/picker.mjs", [
      ["default", t("The selected interval crosses midnight, from 22:30 to 07:15.", "22:30 から翌朝 07:15 までの範囲を選んでいます。")],
      ["cells", t("Two rings mark the start and end of the 8 h 45 min interval.", "文字セルで描いた 2 つの丸が、8 時間 45 分の区間の両端を示します。")],
      ["narrow", t("Press Tab, then ↓ to move the end to 06:15 the next day.", "Tab、↓ の順に押すと、終了時刻が翌日の 06:15 に変わります。")],
      ["sixel", t("The same interval on a 24-hour dial in xterm.", "同じ区間を xterm の 24 時間表示で確認します。")]
    ], "narrow"),
    example("palette", "Palette", "PALETTE", "examples/palette_paint.zig", [
      ["default", t("Compare the contrast of #FF9364 across terminal color modes.", "端末の色数によって #FF9364 のコントラストがどう変わるかを比べます。")],
      ["cells", t("The color controls also work without a graphics protocol.", "画像に対応していない端末でも配色を調整できます。")],
      ["narrow", t("The preview changes while the original color stays visible.", "元の色を表示したままプレビューを調整します。")],
      ["indexed", t("Check the xterm color indices on a light background.", "明るい背景で xterm の色番号を確認します。")],
      ["mono", t("Even in monochrome you can read both contrast ratios, 6.21 and 5.58.", "単色表示でも、強調色のコントラスト比 6.21 と 5.58 を比較できます。")]
    ], "narrow"),
    example("labels", "Labels", "LABELS", "bindings/python/proof.py", [
      ["default", t("The bilingual label for Shin-Osaka extends 78 px past the 760 px boundary.", "「新大阪 Shin-Osaka」は幅 760 px の枠を 78 px はみ出します。")],
      ["cells", t("The text report gives the same overrun in pixels.", "文字表示でも、はみ出した幅をピクセル単位で確認できます。")],
      ["narrow", t("Press f to fit all five station names.", "f で 5 駅の名前をすべて枠に収めます。")],
      ["sixel", t("Check the cut through the first label in xterm.", "xterm で先頭の駅名が切れる位置を確認します。")]
    ], "narrow"),
    example("easing", "Easing", "MOTION", "examples/easing.zig", [
      ["default", t("Drag either red handle to change the timing curve.", "赤いハンドルを動かして時間と進み具合の関係を変えます。")],
      ["cells", t("A reversed character marks the active control point.", "選択中の制御点を反転文字で示します。")],
      ["narrow", t("Press b, then ← to move control point B to 0.660.", "b、← の順に押して制御点 B を 0.660 に移します。")]
    ], "narrow"),
    example("contact-sheet", "Contact sheet", "TILES", "examples/contact_view.zig", [
      ["default", t("Easing is marked. The cursor has moved on to Palette.", "Easing を選択したままカーソルを Palette に移しています。")],
      ["cells", t("Compare the previews as blocks of terminal color.", "端末の色付きセルでサムネイルを比較します。")],
      ["narrow", t("Palette moves to the lower left. Easing keeps its plus sign.", "Palette は左下に移り、Easing には選択を示す + が残ります。")],
      ["mono", t("The plus sign still identifies the marked image.", "単色表示でも + で選択した画像を見分けられます。")]
    ], "narrow"),
    example("logs", "Logs", "LOGS", "examples/log_view.zig", [
      ["default", t("The second match for S19 is the error on line 20.", "S19 の 2 件目の一致は 20 行目のエラーです。")],
      ["narrow", t("The log fills all 56 columns. Tab brings back the file list.", "56 列をログに使い、Tab でファイル一覧に戻ります。")]
    ], "narrow"),
    example("timings", "Timings", "TRACE", "examples/timing_view.zig", [
      ["default", t("Seven of 434 frames took longer than 33.33 ms.", "434 フレームのうち 7 件が 33.33 ms を超えています。")],
      ["narrow", t("Frame 129 ran 41.82 ms over budget.", "129 フレーム目は目標時間を 41.82 ms 超えています。")]
    ], "narrow"),
    example("manual", t("Terminal manual", "端末内マニュアル"), "MANUAL", "tools/manual/reader.mjs", [
      ["default", t("Search results and the Python example share the screen.", "検索結果と Python の作例を並べて読みます。")],
      ["narrow", t("The article fills the pane and keeps the selected match in view.", "記事を画面いっぱいに広げても、選んだ検索結果を見失いません。")]
    ], "narrow")
  ];
}
