// Compile with --strict --noEmit. Focus requires stable IDs for input routing.
import { Focus, view, type Arrangement, type Region, type Tidal, type TrackSpec, type ViewController } from "tidal-kit";
import { LineEditor, type LineEditorView } from "tidal-kit/line-editor";
import type { DiffView, DiffInfo, DiffRow, DiffDrawOptions } from "tidal-kit";
import type { Bounds, LiveAction, LiveOptions, SnapshotSvgOptions, TextAreaSubmissionState } from "tidal-kit";
import type { TestScreen, TestOptions } from "tidal-kit/testing";

import { bindCanvasPointer, bindTextInput } from "tidal-kit/browser-input";
import { CanvasRenderer } from "tidal-kit/canvas";

declare const ui: Tidal, screen: TestScreen;
const grid = ui.dataGrid({ rows: 2, widths: [8] });
const cursorRect: Required<Bounds> | null = grid.cursorBounds();
// @ts-expect-error A pending layout has no cursor rectangle.
grid.cursorBounds().x;
const choices = ui.picker(["A", "B"], { multiple: true });
choices.setReviewEnabled(true);
const reviewing: boolean = choices.reviewing;
// @ts-expect-error The review toggle takes a boolean.
choices.setReviewEnabled(1);
// @ts-expect-error Only the picker can open a review.
choices.reviewing = true;
const svgOptions: SnapshotSvgOptions = { vectorDots: true };
const svg: string = ui.supportsSnapshotSvg ? ui.snapshotSvg(svgOptions) : ui.snapshot();
const screenSvg: string = screen.snapshotSvg();
const rawInput: TestOptions = { draw() {}, maxPasteBytes: 64 };
screen.feed(Uint8Array.of(27));
screen.timeout();
// @ts-expect-error Terminal reads must be bytes.
screen.feed("x");
// @ts-expect-error Vector dots are a boolean option.
ui.snapshotSvg({ vectorDots: 1 });
// @ts-expect-error TestScreen uses the same SVG options as Tidal.
screen.snapshotSvg({ mode: "mono" });

const action: LiveAction = "log";
const options: LiveOptions = { plain: true, text: "Ready" };
const frame: Uint8Array = ui.supportsLive ? ui.renderLive(action, options) : ui.render();
ui.renderLive();
// @ts-expect-error Unrecognized progress action.
ui.renderLive("draw");
// @ts-expect-error Plain output is a boolean choice.
ui.renderLive("finish", { plain: 1 });

declare const custom: ViewController;
view((screen, bounds) => screen.region(bounds).clear());
view({ draw(screen, bounds) { screen.region(bounds).clear(); } });
view({
  draw(screen, bounds) { screen.region(bounds).clear(); },
  handle(e) { return e.type === "key"; },
}, { id: "custom" });
view(custom, { focusable: false });
view(ui.document("read only", 10));
for (const editor of [new LineEditor(), ui.textArea(), ui.picker(["a"]), ui.slider(10)]) {
  view(editor, { id: "editor" });
  view(editor, { focusable: false });
  // @ts-expect-error Interactive controllers require a name.
  view(editor);
}
// @ts-expect-error Method inference must not hide an interactive controller.
view({ draw() {}, handle() { return true; } });
// @ts-expect-error Buttons made from painters still need a pointer target ID.
view(() => {}, { pointerOnly: true, focusable: false });
// @ts-expect-error A keyboard target needs an ID.
view(() => {}, { focusable: true });

declare const entry: HTMLTextAreaElement;
const focus = new Focus({ buttonHover: true });
const hoverRevision: number = focus.hoverRevision;
const cleared: boolean = focus.clearHover();
// @ts-expect-error Hover is an explicit boolean opt-in.
new Focus({ buttonHover: "yes" });
// @ts-expect-error A host may observe revisions but cannot set them.
focus.hoverRevision = 0;
const detach = bindTextInput(entry, focus, () => {}, { clipboard: [new LineEditor(), ui.textArea()] });
// @ts-expect-error A control id can refer to a different editor after redraw.
bindTextInput(entry, focus, () => {}, { clipboard: ["id"] });
detach();
declare const canvas: HTMLCanvasElement;
const renderer = new CanvasRenderer(canvas.getContext("2d")!);
bindCanvasPointer(canvas, renderer, focus, () => {}, { hover: true })();

const draft = ui.textArea({ wrap: "word" });
const submissionState: TextAreaSubmissionState = draft.submissionState;
const submission: string | null = draft.submission();
const acknowledged: boolean = draft.acknowledgeRejection();
// @ts-expect-error A rejected edit blocks submission.
const unchecked: string = draft.submission();
const rows: number = draft.heightForWidth(ui.width, ui.height);
draft.wrap = "glyph";
draft.wrap = "prose";
import type { DrawExcerptOptions, SearchExcerpt } from "tidal-kit";
const label = "build\n保存しました";
const found = ui.find(label, "保存");
if (found) {
  const options: DrawExcerptOptions = { y: 1, highlight: { fg: 0xffffff, bg: 0x275691 } };
  const row: SearchExcerpt = ui.region().drawExcerpt(label, found, options);
  const measured: SearchExcerpt = ui.excerpt(label, found, row.cells);
  // @ts-expect-error A highlight takes a style.
  ui.drawExcerpt(label, found, { highlight: true });
}
// @ts-expect-error Check the find result before requesting an excerpt.
ui.excerpt(label, found);

import type { TextFit } from "tidal-kit";
const fit: TextFit = ui.region().fitText("保存", undefined, { ellipsis: true });
ui.text(0, 0, fit.prefix + (fit.clipped && fit.cells < ui.width ? "…" : ""));
// @ts-expect-error ellipsis reserves a cell, not an arbitrary string.
ui.fitText("abc", 2, { ellipsis: "…" });

const prose = ui.document("海辺。明日", 4, { wrap: "prose" });
prose.reflow(6, { wrap: "prose" });
ui.wrappedHeight(prose.text, 6, { wrap: prose.wrap });
ui.region().wrappedText(prose.text, { wrap: "prose" });
ui.textArea({ value: prose.text, wrap: "prose" });
draft.wrap = null;
// @ts-expect-error Disable soft wrapping with null.
draft.wrap = "none";
// @ts-expect-error The read-only wrapper always has a wrap mode.
ui.wrappedHeight("abc", 3, { wrap: null });

import type { FlowItem, FlowOptions, FlowResult } from "tidal-kit";
const actions: readonly FlowItem[] = [{ width: ui.measure("保存") }, { width: 8, height: 2 }];
const flowOptions: FlowOptions = { rowGap: 1, align: "center" };
const wrapped: FlowResult = ui.flow(ui.region(), actions, flowOptions);
if (wrapped.shown) ui.region(wrapped.rects[0]).clear();
// @ts-expect-error A preferred width is required.
ui.flow(ui.region(), [{ height: 1 }]);
// @ts-expect-error Flow alignment is horizontal.
ui.flow(ui.region(), actions, { align: "top" });

const tracks: readonly TrackSpec[] = [{ min: 8, max: 14, priority: 1 }, { weight: 2 }];
const panes: Arrangement = ui.arrange(ui.region(), "columns", 1, tracks);
if (panes.fits) ui.region(panes.rects[1]).clear();
// @ts-expect-error Geometry needs a complete rectangle.
ui.arrange({ width: 30, height: 4 }, "rows", 1, tracks);
// @ts-expect-error The axis must specify columns or rows.
ui.arrange(ui.region(), "vertical", 1, tracks);

import type { InputEvent, Shortcuts } from "tidal-kit";
declare const decoded: InputEvent;
const scope = ui.shortcuts([
  { id: "save", key: { code: "char", text: "s", ctrl: true }, label: "Save" },
  { id: "quit", key: { code: "escape" }, pointer: false },
  { caption: "↑↓", label: "Move" },
]);
const commands: Shortcuts<"save" | "quit"> = scope;
const shortcutBar = scope.draw(ui.region(), { y: 2, variant: "keycaps" });
const shortcutAction: "save" | "quit" | null = scope.matchUnhandled(decoded) ?? shortcutBar.actionAt(shortcutBar.hit(1, 0));
const numbered: 0 | 7 | null = ui.shortcuts([
  { id: 0, key: { code: "home" } }, { id: 7, key: { code: "end" } },
]).matchUnhandled(decoded);
ui.hintGuide(scope.hints, { disabled: scope.disabled });
// @ts-expect-error A character binding requires text.
ui.shortcuts([{ id: "save", key: { code: "char" } }]);
// @ts-expect-error A caption alone does not bind an ID.
ui.shortcuts([{ id: "save", caption: "Save" }]);
// @ts-expect-error Enable or disable an entry on the table for both input paths.
scope.draw(ui, { disabled: [1] });

import type { HintBarLayout, HintBarOptions, HintItem, HintPlacement, Style } from "tidal-kit";
const shortcuts: readonly HintItem[] = [{ key: "↑↓", label: "Move" }, { key: "Q" }];
const footer = ui.region({ y: 1 });
const bar = {
  primary: 0, trailing: 1, align: "center", reserve: [11] as const,
  theme: footer.themePreset("harbor"), variant: "floating", disabled: new Set([1]), wrap: true,
} satisfies HintBarOptions;
const planned: HintBarLayout = footer.measureHintBar(40, 3, shortcuts, bar);
const slot: HintPlacement | undefined = ui.hintBar(shortcuts, { ...bar, hovered: planned.hit(2, 1), width: 40 }).slots[0];
if (!slot) throw new Error("Expected one placement for the first action");
const cap: Required<Style> = footer.designStyle("keycap", { theme: bar.theme, disabled: slot.disabled });
footer.hintBar(shortcuts, { key: cap, surface: { bg: planned.background } });
// @ts-expect-error A one-shot iterator loses disabled state on redraw.
footer.hintBar(shortcuts, { disabled: [0].values() });
// @ts-expect-error Design states are booleans.
ui.designStyle("text", { focused: 0 });
// @ts-expect-error Bar states use original item indices.
footer.hintBar(shortcuts, { selected: true });
// @ts-expect-error Reserved widths use an array of cell counts.
footer.hintBar(shortcuts, { reserve: 11 });
// @ts-expect-error Unknown variant.
ui.measureHintBar(10, 1, shortcuts, { variant: "popup" });

import type { GuidePosition, HintGuideOptions, HintGuideLayout } from "tidal-kit";
const guideOptions = {
  disabled: bar.disabled, gap: 1, minLabel: 10, system: { styles: { title: { fg: 0xfedcba } } },
} satisfies HintGuideOptions;
const guide: HintGuideLayout = footer.measureHintGuide(30, 5, shortcuts, guideOptions);
const firstHint: GuidePosition = guide.pageDown;
if (ui.supportsHintGuide && footer.supportsHintGuide) {
  footer.hintGuide(shortcuts, { ...guideOptions, first: firstHint, height: 5 });
  ui.hintGuide(shortcuts, { first: guide.next, system: ui.designSystem() });
}
// @ts-expect-error A wrapped line is part of the position.
ui.measureHintGuide(30, 5, shortcuts, { first: { item: 1 } });
// @ts-expect-error Disabled indices must survive redraws.
footer.hintGuide(shortcuts, { disabled: [0].values() });
// @ts-expect-error Full captions do not have bar variants.
ui.hintGuide(shortcuts, { variant: "floating" });

import type { PixelHintBarLayout, PixelHintBarOptions, PixelSurface } from "tidal-kit/pixels";
declare const surface: PixelSurface;
const pixelOptions: PixelHintBarOptions = { ...bar, x: 5, width: 400, cellWidth: 10, cellHeight: 24 };
const drawn: PixelHintBarLayout | null = surface.hintBar(shortcuts, pixelOptions);
if (drawn?.cells.slots[0]) {
  const box = drawn.rect(drawn.cells.slots[0].cap);
  const index: number | null = drawn.hit(box.x, box.y);
}
// @ts-expect-error A pixel bar may require a cell fallback.
surface.hintBar(shortcuts).cells;

const presented: HintBarLayout = surface.presentHintBar(footer, shortcuts, { ...bar, y: 1 });
surface.presentHintBar(ui, shortcuts, { pressed: presented.hit(0, 0) });
// @ts-expect-error Live bars get their pixel metrics from the terminal.
surface.presentHintBar(ui, shortcuts, { cellWidth: 10 });

const diff: DiffView = ui.diffView("@@ -0,0 +1 @@\n+new\n");
const info: DiffInfo = diff.info;
const drawDiff: DiffDrawOptions = { theme: "dusk", width: 80 };
diff.setSplit(true);
diff.draw(ui.region({ x: 1 }), drawDiff);
if (diff.find("new", true)) {
  const line: DiffRow | null = diff.selectedRow;
  if (line?.newLine != null) diff.selectRow(line.index);
}
if (info.selected !== null) diff.row(info.selected);
ui.draw(view(diff, { id: "patch", onActivate() { diff.clearMatch(); } }));
// @ts-expect-error The patch may have no selection.
diff.selectedRow.path;
// @ts-expect-error The copied row is immutable.
if (diff.selectedRow) diff.selectedRow.text = "changed";

const note = ui.textArea({ value: "東京" });
const nameField = new LineEditor();
import type { WorkspaceStatusFact, WorkspaceStatusSlot } from "tidal-kit";
const facts: readonly WorkspaceStatusFact[] = [
  { text: "Connected", short: "On", part: "success", priority: 2 },
  { text: "8 ms", trailing: true, reserveCells: 6 },
];
const statusPane = ui.region({ height: 1 });
const slots: WorkspaceStatusSlot[] = ui.designSystem().measureStatus(statusPane, facts);
const paintedStatus: WorkspaceStatusSlot[] = statusPane.workspaceStatus({}, facts, { gapCells: 1 });
// @ts-expect-error Status facts are text, not keyboard hints.
ui.workspaceStatus({}, [{ key: "q", label: "Quit" }]);
// @ts-expect-error Status part must be a design system part.
ui.workspaceStatus({}, [{ text: "Warning", part: "warn" }]);

const fieldSystem = ui.designSystem({ styles: { field: { add: 1 } } });
const nativeField: boolean = note.supportsStyled;
note.draw(ui, { system: fieldSystem, disabled: true });
nameField.draw(ui.region({}), { system: {}, disabled: false, placeholder: "名前", height: 2 });
// @ts-expect-error Disabled is a boolean.
note.draw(ui, { disabled: 1 });
// @ts-expect-error Field patches use numeric colors.
nameField.draw(ui, { system: { styles: { field: { fg: "green" } } } });

const textSurface = { width: ui.width, height: ui.height, measure: ui.measure.bind(ui),
  fill: ui.fill.bind(ui), text: ui.text.bind(ui) };
const plain = { theme: { fg: 0x3388ff }, placeholder: "名前" };
const styled = { system: fieldSystem, placeholder: "名前" };
declare const optionalStyle: LineEditorView;
nameField.draw(textSurface, plain);
nameField.draw(ui, styled);
nameField.draw(ui.region({}), plain);
declare const target: Tidal | Region;
nameField.draw(target, optionalStyle);
// @ts-expect-error A plain text surface cannot resolve a design system.
nameField.draw(textSurface, styled);
// @ts-expect-error The options might contain a system.
nameField.draw(textSurface, optionalStyle);

import type { AnsiColumns, AnsiLineOptions, IndexedAnsiLine, IndexedAnsiLineDrawOptions, IndexedAnsiLineFindOptions } from "tidal-kit";
const logPane = ui.region({ y: 1, height: 1 });
if (logPane.supportsIndexedAnsiLine) {
  const options: AnsiLineOptions = { tabStop: 8, colors: "plain", maxWidth: 16 };
  const log: IndexedAnsiLine = logPane.indexAnsiLine("\x1b[1m東京", options);
  // @ts-expect-error A reusable options object may contain tabStop, even with the original value.
  log.draw(logPane, options);
  const { tabStop, ...drawOptions } = options;
  log.draw(logPane, drawOptions);
  const hit: AnsiColumns | null = log.find(Uint8Array.of(97));
  const search: IndexedAnsiLineFindOptions = { caseSensitive: true, backward: true };
  log.draw(logPane, { highlight: log.find("東京", search) });
  // @ts-expect-error Search flags are booleans.
  log.find("東京", { backward: 1 });
  // @ts-expect-error Match case with caseSensitive.
  log.find("東京", { caseSensitive: "true" });
  const paint: IndexedAnsiLineDrawOptions = { scroll: 1, colors: "plain", highlight: hit, ellipsis: true };
  const columns: number = log.draw(ui, paint);
  log.draw(logPane, { highlight: hit && { ...hit, attrs: 1 } });
  view(log, { width: 10 });
  // @ts-expect-error Tab spacing belongs to the index.
  log.draw(ui, { tabStop: 4 });
  // @ts-expect-error A highlight needs both bounds.
  log.draw(ui, { highlight: { start: 2 } });
  // @ts-expect-error Ellipsis is a boolean.
  log.draw(ui, { ellipsis: 1 });
  // @ts-expect-error An index is immutable.
  log.width = 5;
  log.destroy();
}
