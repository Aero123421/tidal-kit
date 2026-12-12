// Example data only. The image slots refer to user-supplied PNG files.
export function sampleEntries(count = 0) {
  const desktop = count ? 1 : undefined;
  const mobile = count > 1 ? 2 : desktop;
  return [
    {agent:"You", title:"二色刷り", text:"スマホでも絵を見ながらインクを選びたい。"},
    {agent:"Browser", kind:"tool", title:"Desktop   1280 × 820", image:desktop,
      text:"右のパネルに原稿、インク、製版の順に操作が並んでいます。"},
    {agent:"Editor", text:"狭い画面では操作パネルを作品の下へ移します。\n原稿の候補は横一列に収めます。"},
    {agent:"Patch", kind:"diff", title:"src/Gallery.css",
      text:"@@ -42,3 +42,4 @@\n @media (width < 720px) {\n-  .proof { grid-template-columns: 1fr 18rem; }\n+  .proof { grid-template-columns: 1fr; }\n+  .plates { display: flex; }\n }"},
    {agent:"Browser", kind:"tool", title:"Mobile   390 × 790", image:mobile,
      text:"作品と色のボタンが一画面に収まりました。\n操作パネルは原稿サムネイルの下に続きます。"},
    {agent:"Tests", kind:"tool", title:"Gallery   4 passed",
      text:"✓ 原稿の切り替え\n✓ インクの選択\n✓ 原稿との比較\n✓ PNG 保存"},
    {agent:"Review", title:"双鯉", image:desktop, text:"PCでは右側、スマホでは作品の下に、濃藍と朱色のボタンが並びます。"},
  ];
}
