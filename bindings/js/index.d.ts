export type { BatchRecord } from "./batch.js";

// Node projects can omit lib.dom, which supplies WebAssembly.Module.
type WasmSource = ArrayBuffer | Uint8Array | (typeof globalThis extends {
  WebAssembly: { Module: { prototype: infer Module } };
} ? Module : never);

/** RGB integer 0x000000–0xffffff. */
export type Color = number;
/** Lightness (0..1), chroma (nonnegative OKLab units) and hue in degrees. */
export interface Oklch { l: number; c: number; h: number }
/** Fixed xterm palette index (16..255) and the corresponding RGB color. */
export interface IndexedColor { index: number; color: Color }
export declare const Attr: Readonly<{
  bold: 1; dim: 2; italic: 4; underline: 8; reverse: 16; strike: 32;
}>;
export interface Colors { fg?: Color; bg?: Color }
export interface Style extends Colors { attrs?: number }
/** Independent copy, before color-mode conversion. A wide glyph's continuation
 * column has width zero and empty text. */
export interface Cell extends Required<Style> {
  text: string;
  width: 0 | 1 | 2;
}
export interface TextCursor { x: number; y: number }
/** Offsets in the original label's UTF-8 bytes, end exclusive. */
export interface MatchRange { start: number; end: number }
/** start and end delimit the visible UTF-8 source, excluding markers. */
export interface SearchExcerpt extends MatchRange {
  /** Visible highlight in absolute UTF-8 bytes, end exclusive. */
  hitStart: number;
  hitEnd: number;
  /** Highlight in relative display cells, end exclusive. Includes the leading marker offset.
   * If only an ellipsis fits, that marker is highlighted and match is empty. */
  highlightStart: number;
  highlightEnd: number;
  /** Total display width including both markers. */
  cells: number;
  /** Whether the display includes a leading or trailing ellipsis. */
  leading: boolean;
  trailing: boolean;
  /** Whether the entire match is visible. */
  fullHit: boolean;
  /** Exact visible source segments without markers or substitutions. The match
   * expands to whole graphemes and display glyphs, then clips to fit. */
  before: string;
  match: string;
  after: string;
  /** One-line preview with ellipses. CRLF, CR and LF each become one ↵ and tab becomes ⇥.
   * Use drawExcerpt to keep isolated combining marks separate from inserted symbols. */
  text: string;
}
export interface DrawExcerptOptions extends Bounds, Style {
  /** Defaults to swapped foreground and background and the normal attributes plus bold. */
  highlight?: Style;
}
export interface AnsiLineOptions extends Style {
  /** Visible columns. Partially visible wide glyphs become styled spaces. */
  maxWidth?: number;
  /** Number of terminal cells to skip from the start of the line. */
  scroll?: number;
  /** Tab spacing in cells, 0..255. Default 4. Zero acts as 1. */
  tabStop?: number;
  /** Default all. Foreground protects background and reverse. Plain ignores
   * all SGR styling, keeping the supplied base style. */
  colors?: "all" | "foreground" | "plain";
}
export interface Bounds { x?: number; y?: number; width?: number; height?: number }
/** Zero-based terminal columns before scrolling. The end is exclusive. */
export interface AnsiColumns { start: number; end: number }
export interface IndexedAnsiLineFindOptions {
  /** Match case exactly. Default false uses Unicode simple case folding. */
  caseSensitive?: boolean;
  /** Return the last visible occurrence, including overlaps. Default false. */
  backward?: boolean;
}
export interface IndexedAnsiLineDrawOptions extends Bounds, Omit<AnsiLineOptions, "tabStop"> {
  /** Set tab spacing only when calling indexAnsiLine, even when reusing options. */
  tabStop?: never;
  /** Base style inherited by view(line). Explicit fg, bg and attrs take priority. */
  style?: Style;
  /** Replace the final cell with … when text extends beyond the right edge. */
  ellipsis?: boolean;
  /** Defaults to swapped base foreground and background with no attributes. */
  highlight?: (AnsiColumns & Style) | null;
}
/** A snapshot owned by its original screen. Tab spacing is fixed at creation. */
export declare class IndexedAnsiLine {
  private constructor();
  /** Full width in terminal cells up to the first LF. */
  readonly width: number;
  /** First visible literal match by default. Queries must be valid UTF-8,
   * at most 512 bytes. Empty queries and misses return null. */
  find(query: string | Uint8Array, options?: IndexedAnsiLineFindOptions): AnsiColumns | null;
  /** Draw at most one row, clipped to the bounds and maxWidth. Returns cells painted. */
  draw(area: Tidal | Region, options?: IndexedAnsiLineDrawOptions): number;
  /** Idempotent. Destroying the screen also releases the line. */
  destroy(): void;
}
export type FormStatus = "normal" | "pending" | "valid" | "invalid";
export interface FormOptions {
  message?: string;
  status?: FormStatus;
  /** Minimum label column in cells, to align a group of fields. */
  labelWidth?: number;
  /** Stack when fewer input cells remain. Zero or omitted selects 12. */
  minInput?: number;
  /** Keep room for the status marker and message across updates. */
  reserveMessage?: boolean;
  theme?: Theme;
}
export interface FormRowOptions extends FormOptions, Bounds {}
/** Rectangles are local to the row. A hidden part has zero width. */
export interface FormLayout {
  label: Required<Bounds>;
  input: Required<Bounds>;
  message: Required<Bounds>;
  marker: Required<Bounds>;
  /** Desired rows at this width, even when less height is available. */
  height: number;
  stacked: boolean;
  labelClipped: boolean;
  messageClipped: boolean;
}
export interface HintItem {
  key: string;
  label?: string;
  /** Omit to require the full label. An empty string permits the bare key. */
  compact?: string;
  /** 0..255, higher first. Earlier items win ties. */
  priority?: number;
}
/** One decoded character or named key. Unspecified modifiers mean false. */
export type ShortcutKey = Partial<Modifiers> & (
  | { code: "char"; text: string }
  | { code: Exclude<KeyCode, "char">; text?: "" }
);
export type ShortcutId = string | number;
export type ShortcutEntry<Id extends ShortcutId = ShortcutId> = Omit<HintItem, "key"> & {
  /** Disabled entries keep their hint, but cannot trigger either input path. */
  disabled?: boolean;
  /** Set false for keyboard-only actions. */
  pointer?: boolean;
} & (
  | { id: Id; key: ShortcutKey; caption?: string }
  | { id?: never; key?: never; caption: string }
);
export interface ShortcutLayout<Id extends ShortcutId> extends HintBarLayout {
  /** Pass the original hint index after a completed click on this active layout.
   * Returns null for hidden, disabled, informational and keyboard-only items. */
  actionAt(index: number | null): Id | null;
}
export interface Shortcuts<Id extends ShortcutId> {
  readonly hints: readonly Readonly<HintItem>[];
  readonly disabled: readonly number[];
  /** Offer keys to the focused control first. Exact case and modifiers, even
   * for hints hidden by a narrow layout. Never consumes or dispatches events. */
  matchUnhandled(event: InputEvent): Id | null;
  /** Draw the active scope. Discard prior click targets on a scope change. */
  draw(area: Tidal | Region, options?: Omit<HintBarOptions, "disabled"> & Bounds): ShortcutLayout<Id>;
}
export interface HintStyle {
  /** Preferred cell gap, default 2. Shrinks to 1 as needed. */
  gap?: number;
  align?: "left" | "center" | "right";
  /** Original zero-based index. Emphasis only. */
  pressed?: number | null;
  key?: Style;
  label?: Style;
}
export interface HintOptions extends HintStyle, Bounds {}
export interface HintSpan {
  /** Column relative to the start of the hint row. */
  readonly x: number;
  /** Hidden items have zero width. */
  readonly width: number;
  readonly compact: boolean;
}
export interface HintLayout {
  readonly shown: number;
  /** Includes gaps and excludes alignment padding. */
  readonly width: number;
  /** One span per input item in declaration order. */
  readonly spans: readonly HintSpan[];
  /** Original index at a local column, or null for gaps and padding. */
  hit(column: number): number | null;
}
export type ThemePreset = "default" | "dusk" | "highContrastDark" | "highContrastLight" | "paper" | "harbor";
export type DesignRole = "text" | "muted" | "accent" | "border" | "surface" | "control" | "keycap" | "selection" | "progress";
export interface DesignOptions {
  theme?: Theme;
  hovered?: boolean;
  selected?: boolean;
  focused?: boolean;
  pressed?: boolean;
  disabled?: boolean;
}
export type DesignState = Omit<DesignOptions, "theme">;
export type DesignPart = "body" | "title" | "secondary" | "accent" | "rule" |
  "row" | "marker" | "lineNumber" | "match" | "success" | "warning" | "danger" |
  "field" | "button" | "tab" | "header" | "footer";
export interface PartPatch extends Colors {
  /** Blend the supplied colors over the resolved state. 0..255, default 255. */
  opacity?: number;
  /** Attribute bits to clear before adding new bits. */
  remove?: number;
  add?: number;
}
export interface DesignSystemOptions {
  /** Omit for Harbor. */
  theme?: Theme;
  density?: "regular" | "compact" | "spacious";
  /** Override automatic spacing, in cells. Zero is explicit. */
  insetCells?: number;
  gapCells?: number;
  styles?: Partial<Record<DesignPart, PartPatch>>;
}
export interface WorkspaceOptions {
  /** Default 80. Below this width one pane fills the area. */
  breakpoint?: number;
  /** Bounds for the list width, default 30..52. */
  minimum?: number;
  maximum?: number;
  /** List width percentage, default 40. */
  percent?: number;
  /** On a single pane, show detail and give the list zero width. */
  detailOnly?: boolean;
}
export interface WorkspaceHeading {
  title: string;
  context?: string;
  meta?: string;
  inset?: number;
}
/** A single-line status phrase. Both forms must contain a visible glyph when supplied. */
export interface WorkspaceStatusFact {
  text: string;
  /** Optional shorter form. Empty means omitted. */
  short?: string;
  /** Defaults to secondary. */
  part?: DesignPart;
  /** 0..255, higher first. Earlier items win ties. */
  priority?: number;
  /** Place on the right, retaining source order on each edge. */
  trailing?: boolean;
  /** Minimum column width, 0..8192. Reservations yield together when space is tight. */
  reserveCells?: number;
}
export interface WorkspaceStatusSlot {
  /** Absolute visible text bounds, excluding reserved padding. All zeros when hidden. */
  bounds: Required<Bounds>;
  form: "hidden" | "full" | "short";
}
export interface WorkspaceRow extends DesignState {
  label: string;
  meta?: string;
  strong?: boolean;
  /** Cells to reserve for the label before showing meta. Default 12. */
  minimum?: number;
  /** Half-open UTF-8 byte range in label. Accepts the result of ui.find(). */
  match?: MatchRange | null;
}
export interface WorkspaceRowLayout {
  label: Required<Bounds>;
  meta: Required<Bounds>;
  /** Full label width, even when clipped. */
  labelCells: number;
  clipped: boolean;
}
/** Immutable configuration. Measurements use the creating screen's Wasm
 * module and work on any absolute cell rectangle within 0..8192. */
export declare class DesignSystem {
  private constructor();
  readonly theme: Readonly<Required<Theme>>;
  readonly density: NonNullable<DesignSystemOptions["density"]>;
  readonly insetCells?: number;
  readonly gapCells?: number;
  readonly styles: Readonly<Partial<Record<DesignPart, Readonly<PartPatch>>>>;
  style(part: DesignPart, state?: DesignState): Required<Style>;
  spacing(width: number): { inset: number; gap: number };
  split(area: Required<Bounds>, options?: WorkspaceOptions): {
    list: Required<Bounds>; detail: Required<Bounds> | null;
  };
  /** Measure 0..64 facts in absolute cells. Returns one slot per fact in source order. */
  measureStatus(area: Required<Bounds>, facts: readonly WorkspaceStatusFact[]): WorkspaceStatusSlot[];
  measureRow(area: Required<Bounds>, row: WorkspaceRow): WorkspaceRowLayout;
}
export type HintVariant = "minimal" | "keycaps" | "segmented" | "floating" | "toolbar";
export interface HintBarOptions extends HintStyle {
  /** Defaults to minimal. Floating needs three rows, toolbar two. */
  variant?: HintVariant;
  theme?: Theme;
  /** Cells per side of the item (0..8192). Keycaps also pad the key
   * before its label. Omit for automatic. */
  padding?: number;
  /** Preferred content widths before padding, in cells (0..8192) by input index.
   * Zero or omitted entries use natural widths. Extra space is inert.
   * All reservations yield together when space is tight. */
  reserve?: readonly number[];
  /** Keep at least gap cells between items on the same row. If omitted,
   * the gap may shrink to one cell to make room for further actions. */
  keepGap?: boolean;
  /** Use additional rows if available. Defaults to false. */
  wrap?: boolean;
  /** Omit for the variant default. An empty string suppresses separators. */
  separator?: string;
  /** Accent this item's key and label without selecting it. Zero-based. */
  primary?: number | null;
  /** First right-aligned item (zero-based). Earlier items align left. Overrides align. */
  trailing?: number | null;
  /** Interaction states use original zero-based indices. */
  hovered?: number | null;
  selected?: number | null;
  focused?: number | null;
  /** Reusable across measurement and successive draws. */
  disabled?: readonly number[] | ReadonlySet<number>;
  surface?: Style;
  divider?: Style;
}
export interface HintPlacement {
  readonly bounds: Required<Bounds>;
  /** Includes key padding. */
  readonly cap: Required<Bounds>;
  readonly key: Required<Bounds>;
  readonly label: Required<Bounds>;
  /** Separator preceding this item. */
  readonly separator: Required<Bounds>;
  readonly compact: boolean;
  readonly disabled: boolean;
}
export interface HintBarLayout {
  readonly shown: number;
  /** All rectangles are local to the bar. The frame includes any border. */
  readonly frame: Required<Bounds>;
  /** Actual variant after fallback to fit available rows. */
  readonly variant: HintVariant;
  readonly gap: number;
  readonly padding: number;
  /** Resolved background color under the bar. */
  readonly background: Color;
  /** One slot per input item. Hidden items have zero-width bounds. */
  readonly slots: readonly HintPlacement[];
  /** Original index at a local cell, or null for disabled items, gaps and borders. */
  hit(x: number, y: number): number | null;
}
/** Zero-based action and wrapped line within that action. */
export interface GuidePosition {
  readonly item: number;
  readonly line: number;
}
export interface HintGuideOptions extends Pick<HintBarOptions, "disabled"> {
  /** Keep the returned first position when resizing. Home is { item: 0, line: 0 }. */
  first?: GuidePosition;
  /** Cells between the key and caption. Zero selects the default of 2. */
  gap?: number;
  /** Stack captions below keys when fewer cells remain. Zero selects 12. */
  minLabel?: number;
  /** Title styles apply to keys, body styles to full captions. */
  system?: DesignSystem | DesignSystemOptions;
}
export interface HintGuideLayout {
  readonly first: GuidePosition;
  readonly previous: GuidePosition;
  readonly next: GuidePosition;
  readonly pageUp: GuidePosition;
  readonly pageDown: GuidePosition;
  readonly last: GuidePosition;
  /** Exclusive end of the visible action range starting at first.item. */
  readonly end: number;
  readonly count: number;
  readonly rows: number;
  readonly totalRows: number;
  /** Aligned caption column. Long keys can stack individually. Zero stacks all keys. */
  readonly labelX: number;
}
export interface LayerOptions extends Bounds {
  /** Crop origin in the saved layer, in cells. Defaults to (0, 0). */
  sourceX?: number;
  sourceY?: number;
  /** Keep the destination under plain spaces, including colored spaces. */
  skipSpaces?: boolean;
}
/** An immutable cell snapshot owned by the capturing screen. */
export declare class Layer {
  private constructor();
  /** Absolute clipped source bounds at capture time. */
  readonly bounds: Readonly<Required<Bounds>>;
  readonly width: number;
  readonly height: number;
  /** Release early. Safe to repeat. The screen closes remaining layers. */
  destroy(): void;
}
export interface RestyleOptions extends Bounds, Colors {
  /** Blend only the supplied colors. Integer 0..255, default 255. */
  opacity?: number;
  /** Attr mask to set after removing attributes. */
  add?: number;
  /** Attr mask to clear before adding attributes. */
  remove?: number;
}
/** Absolute terminal cells. An omitted width or height means one cell. */
export interface PopupAnchor { x: number; y: number; width?: number; height?: number }
export type PopupSide = "below" | "above" | "right" | "left";
export interface PopupPlacement {
  side?: PopupSide;
  align?: "start" | "center" | "end";
  gap?: number;
  /** Default flip also tries the opposite side. Around tries all four. */
  policy?: "flip" | "around" | "fixed";
}
export interface PopupOptions extends PopupPlacement { width: number; height: number }
export interface Popup { area: Required<Bounds>; side: PopupSide }
/** Measured size in cells, 0..8192. Zero on either axis hides the item and its gap. */
export interface FlowItem {
  width: number;
  /** Defaults to one row. */
  height?: number;
}
export interface FlowOptions {
  /** Space between items on a line, 0..8192. Defaults to one cell. */
  gap?: number;
  /** Preferred space between lines, 0..8192. Shrinks before clipping. Defaults to zero. */
  rowGap?: number;
  /** Align each line independently. Defaults to left. */
  align?: "left" | "center" | "right";
}
export interface FlowResult {
  /** Absolute cells in input order. Hidden items get an all-zero rectangle. */
  rects: Required<Bounds>[];
  /** Occupied height including gaps. */
  height: number;
  /** Visible lines including a partially clipped last line. */
  lines: number;
  /** Visible items including partially clipped ones. */
  shown: number;
  /** Actual space between lines. */
  rowGap: number;
}
export interface TrackSpec {
  /** Minimum cells, 0..8192. Zero or omitted means one. */
  min?: number;
  /** Maximum cells, up to 8192. Zero or omitted means unlimited. */
  max?: number;
  /** Share of extra cells, 0..65535. Zero or omitted means one. */
  weight?: number;
  /** Zero or omitted means required. Higher optional priorities (1..255) win. */
  priority?: number;
}
export interface Arrangement {
  /** Absolute cells in input order. Hidden tracks have all fields set to zero. */
  rects: Required<Bounds>[];
  /** False if no track fits or any required minimum cannot fit. */
  fits: boolean;
  shown: number;
  /** Actual spacing between adjacent visible tracks. */
  gap: number;
  /** Unassigned cells at the end of the axis. */
  spare: number;
}
export interface TileOptions {
  /** Positive cell sizes. A single tile may shrink to fit the available area. */
  minWidth: number;
  minHeight: number;
  gapX?: number;
  gapY?: number;
  /** Zero (default) removes the cap on that axis. */
  maxColumns?: number;
  maxRows?: number;
  /** Preferred first item. Aligned to a row and clamped to the last page. */
  first?: number;
  /** Scroll as little as possible to include this item. */
  reveal?: number;
}
/** Immutable page geometry. Query while the screen is open. Recompute after resize. */
export declare class Tiles {
  private constructor();
  readonly area: Readonly<Required<Bounds>>;
  readonly count: number;
  readonly first: number;
  /** Exclusive upper bound of the visible indices. */
  readonly end: number;
  readonly columns: number;
  readonly rows: number;
  readonly gapX: number;
  readonly gapY: number;
  /** Absolute cells, or null for an item outside this page. */
  rect(index: number): Required<Bounds> | null;
  /** Absolute cells. Gutters and unused slots miss. */
  hit(x: number, y: number): number | null;
  /** Arrow, page, home or end navigation across pages. Null for no move. */
  step(index: number, code: KeyCode): number | null;
}
/** Prose also looks for breaks around East Asian characters and keeps
 * common punctuation with its text when space permits. */
export type Wrap = "word" | "glyph" | "prose";
export interface TextFit {
  /** Unmodified source prefix, without a marker. */
  prefix: string;
  /** Cells occupied by the prefix alone. */
  cells: number;
  /** True when any source text was omitted. */
  clipped: boolean;
}
export interface WrappedTextOptions extends Bounds, Style {
  /** First wrapped row to display, zero-based. */
  offset?: number;
  /** Default word. Word and prose omit spaces at soft breaks. Glyph keeps all spaces. */
  wrap?: Wrap;
}
/** A clipped image target for this draw. Later overlays can force cell output. */
export interface ImageMetrics {
  /** Target pixels. Cells and estimated targets use 8 × 16 pixels per cell. */
  width: number;
  height: number;
  /** Recommended bitmap, at most 4096 per axis and 1,048,576 total pixels. */
  rasterWidth: number;
  rasterHeight: number;
  kind: "cells" | "estimated" | "measured";
}
/** Destination in terminal cells. Clips to the screen before fitting. */
export interface RGBPlacement extends Bounds {
  fit?: "contain" | "cover" | "stretch";
  /** Defaults to quadrants. A mono screen always selects luminance glyphs. */
  mode?: "quadrants" | "half" | "mono";
  /** Letterbox color, default black. */
  background?: Color;
}
export interface ThemeColors {
  bg: Color;
  fg: Color;
  accent: Color;
  /** Require 7:1 text contrast and 3:1 borders. Defaults to 4.5:1 text. */
  highContrast?: boolean;
}
export interface Theme extends Style {
  accent?: Color;
  muted?: Color;
  /** Background for buttons and selections. */
  surface?: Color;
  /** Set to style panel borders and progress tracks, using accent for fill. */
  edge?: Color;
}
export declare const defaultTheme: Readonly<Required<Theme>>;
/** Apply to a tree with ui.draw(tree, { theme: themes.highContrastLight }) or to a subtree. */
export declare const themes: Readonly<Record<
  "default" | "dusk" | "highContrastDark" | "highContrastLight", Readonly<Required<Theme>>
>>;
/** Control callbacks are synchronous. Handle background tasks without returning a promise. */
export interface Layout extends Style, Bounds {
  id?: string;
  flex?: number;
  basis?: number;
  /** A theme alone returns this subtree to legacy painting. */
  theme?: Theme;
  /** Opt in for this subtree. Combining system and theme here throws TypeError. */
  system?: DesignSystem | DesignSystemOptions;
  focusable?: boolean;
  disabled?: boolean;
  /** Route left drag and release to this control. Defaults to automatic for
   * view controllers whose handle() accepts the press. Set false to opt out. */
  capturePointer?: boolean;
  /** End a captured drag without committing it, e.g. on blur or removal. */
  onPointerCancel?(): void;
  /** Synchronous. Returning a promise is a runtime error. */
  onActivate?(): void;
  /** Return true to consume an event before activation. */
  onEvent?(e: InputEvent): boolean | void;
}
export interface ViewLayout extends Layout {
  /** With an id, receive pointer events without taking keyboard focus. */
  pointerOnly?: boolean;
  /** For pointerOnly actions. Confirm on press (default) or release inside. */
  activateOn?: "press" | "release";
  /** After an accepted TextArea edit or a change to a LineEditor value. */
  onEdit?(): void;
  /** Plain Enter on a single-line editor. A rejected edit blocks submission until recovery. */
  onSubmit?(): void;
}
export interface TextLayout extends Layout {
  align?: "left" | "center" | "right";
  /** Resolve a semantic part when a system is active. Defaults to body. */
  part?: DesignPart;
}
export interface Container extends Layout {
  padding?: number;
  paddingX?: number;
  paddingY?: number;
  gap?: number;
  wrap?: boolean;
  lineGap?: number;
  lineSize?: number;
  justify?: "start" | "center" | "end";
  alignItems?: "start" | "center" | "end";
}
export interface Box extends Container {
  border?: Color;
  /** Draw in the top border when a system is active. */
  title?: string;
}
export interface Grid extends Container {
  columns?: number;
  minColumnWidth?: number;
  rowHeight?: number;
}
/** A mounted dialog isolates input within one Focus tree even when clipped.
 * Place dialogs outside virtual row factories to keep them mounted on scroll. */
export interface Modal extends Box {
  id: string;
  /** Direct stack child. Use an earlier visible control ID or an absolute point/rectangle.
   * Replaces x/y. A missing anchor hides the menu while keeping its modal scope. */
  anchor?: string | PopupAnchor;
  /** Placement gap is separate from the layout gap between children. */
  placement?: PopupPlacement;
  /** Dismiss on a left press outside the final border. Default false. */
  dismissOnOutsidePress?: boolean;
  onDismiss?(): void;
}
export interface Button extends Layout {
  id: string;
  /** Preserve keyboard focus. Provide a keyboard equivalent in the app. */
  pointerOnly?: boolean;
  /** Default "press". "release" captures the pointer and activates only
   * on release inside the same button. Enter and Space activate immediately. */
  activateOn?: "press" | "release";
}
export interface Virtual extends Layout {
  count: number;
  first?: number;
  viewport?: Viewport;
  /** With id, viewport and Focus, select a pressed row before onActivate and
   * route wheel input over this list. Defaults to focusable. Set true without
   * focusable to keep keyboard focus in a separate control such as a filter.
   * With focusable and pointer: false, handle gestures in onEvent. Only
   * keyboard input automatically invokes the list's onActivate. */
  pointer?: boolean;
}
/** Absolute clipped cell bounds. The painter owns only this rectangle. */
export interface ViewBounds extends Readonly<Required<Bounds>> {
  readonly focused: boolean;
  readonly disabled: boolean;
  readonly style: Readonly<Required<Style>>;
  readonly theme: Readonly<Required<Theme>>;
  /** Resolved inherited system, absent for legacy views. */
  readonly system?: DesignSystem;
}
/** Drawing and input handling must finish synchronously. */
export interface ViewController {
  draw(ui: Tidal, bounds: ViewBounds): void;
  handle?(event: InputEvent): boolean | void;
  /** Opt a persistent editor into input before repaint. Replace the symbol when loading another document. */
  readonly inputKey?: symbol | undefined;
  /** Drop drag state on losing capture without a matching release. */
  cancelPointer?(): void;
}
export type Painter = Picker | Slider | TextArea | ViewController | ((ui: Tidal, bounds: ViewBounds) => void);
export type Item = (index: number, selected: boolean, width: number) => Tree;
export type Tree =
  | { kind: "text"; options: TextLayout; value: string }
  | { kind: "progress"; options: Layout; value: number }
  | { kind: "view"; options: ViewLayout; painter: Painter }
  | { kind: "button"; value: string; options: Button }
  | { kind: "grid"; options: Grid; children: Tree[] }
  | { kind: "stack"; options: Container; children: Tree[] }
  | { kind: "modal"; options: Modal; children: Tree[] }
  | { kind: "virtual"; options: Virtual; item: Item }
  | { kind: "spacer"; options: { flex: number } }
  | { kind: "row" | "column" | "box"; options: Box; children: Tree[] };
export declare function text(value: string, options?: TextLayout): Tree;
export declare function progress(value: number, options?: Layout): Tree;
export declare function spacer(flex?: number): Tree;
export declare function row(options: Container, ...children: Tree[]): Tree;
export declare function column(options: Container, ...children: Tree[]): Tree;
export declare function box(options: Box, ...children: Tree[]): Tree;

export declare function grid(options: Grid, ...children: Tree[]): Tree;
export declare function stack(options: Container, ...children: Tree[]): Tree;
export declare function modal(options: Modal, ...children: Tree[]): Tree;
export declare function button(value: string, options: Button): Tree;
type PassiveView = ViewLayout & ({ id: string } | { focusable?: false; pointerOnly?: false });
type ControllerView = ViewLayout & ({ id: string } | { focusable: false; pointerOnly?: false });
/** Use an id for interactive views. For display alone pass focusable: false. */
export declare function view(painter: ViewController & { handle?: never }, options?: PassiveView): Tree;
export declare function view(painter: (ui: Tidal, bounds: ViewBounds) => void, options?: PassiveView): Tree;
export declare function view(painter: ViewController, options: ControllerView): Tree;
export declare function view(painter: Painter, options: ControllerView): Tree;
export declare function virtualList(options: Virtual, item: Item): Tree;
export declare class Focus {
  /** Opt in to caption hover. Request buttonless motion separately from the host. */
  constructor(options?: { buttonHover?: boolean });
  readonly buttonHover: boolean;
  /** Changes on hover transitions, even if dispatch returns false. */
  readonly hoverRevision: number;
  /** Clear the cue without cancelling capture. Returns true if a redraw is needed. */
  clearHover(): boolean;
  readonly id: string | undefined;
  readonly modalId: string | undefined;
  /** The current owner of a left-button drag, if any. */
  readonly capturedId: string | undefined;
  /** Cancel the current gesture without changing focus. False when idle. */
  cancelPointer(): boolean;
  /** A release button held inside its hit area. Undefined while dragged outside. */
  readonly pressedId: string | undefined;
  /** The current layout contains at least one custom view. */
  readonly hasViews: boolean;
  /** Absolute clipped layout rectangle for a visible control in the last draw.
   * Defaults to the focused control. Does not re-run painters or row factories. */
  bounds(id?: string): Readonly<Required<Bounds>> | undefined;
  /** Control ID at this absolute cell, ignoring capture. Undefined for no target or stale input. */
  hit(x: number, y: number): string | undefined;
  /** Visibility of the original standard button label in the last drawn tree.
   * Empty, disabled, stale and non-button targets report hidden. */
  buttonCaption(id: string): "hidden" | "partial" | "full";
  /** Detach the tree and cancel capture without clearing the screen. Reusable after a new draw. */
  reset(): void;
  /** Suppress stale actions until draw. With no argument, discard in-flight
   * paste and left-press reports even if the next frame reuses the same IDs.
   * A synchronous, side-effect-free tree lets an unchanged, visible editor
   * keep accepting input meanwhile. Request a redraw separately. */
  invalidate(current?: { ui: Tidal; tree: () => Tree }): void;
  focus(id: string): boolean;
  /** Visible neighbor in an arrow direction, without changing focus. No wrapping. */
  neighbor(code: KeyCode): string | undefined;
  /** Opt in to directional navigation. False for other keys or no painted neighbor. */
  moveFocus(code: KeyCode): boolean;
  next(reverse?: boolean): boolean;
  dispatch(event: InputEvent): boolean;
}
/** Keep one viewport per list. Changes during that list's draw throw. */
export declare class Viewport {
  readonly first: number;
  readonly selected: number;
  /** Current selection for Enter, or null for an empty, hidden or unpainted
   * list, after resize, or after a stale press until a successful redraw.
   * Keyboard navigation after a data change can still submit immediately. */
  readonly activationIndex: number | null;
  readonly rows: number;
  readonly count: number;
  /** Called by virtualList. After replacing data, call fit(count, list.rows)
   * even if count is unchanged to invalidate row presses until repaint. */
  fit(count: number, rows: number): void;
  /** Select an item with the minimum scroll needed to reveal it. */
  select(index: number): void;
  /** Place the selected item on a preferred visible row (zero-based).
   * Clamps at either end. Useful for restoring a view after a resize. */
  place(index: number, row: number): void;
  handle(event: InputEvent): boolean;
}
/** Immutable metadata for the most recent recorded draw. Indices are in
 * declaration order, including clipped static children. Unbuilt virtual
 * rows have no entries. Geometry is absolute even when drawing a Region. */
export interface ViewRecord {
  readonly index: number;
  readonly parent: number | undefined;
  readonly depth: number;
  /** Nearest modal record, or undefined for the base layer. */
  readonly scope: number | undefined;
  readonly kind: Tree["kind"] | "unknown";
  readonly id: string | undefined;
  readonly outer: Readonly<Required<Bounds>>;
  readonly content: Readonly<Required<Bounds>>;
  /** Area contributed to the Focus hit map, including blocking paint. */
  readonly clip?: Readonly<Required<Bounds>>;
  /** Index of the eligible control behind this layer's cells, before later paint. */
  readonly target?: number | undefined;
  readonly constraints: Readonly<Pick<Grid, "width" | "height" | "basis" | "flex" | "gap" |
    "padding" | "paddingX" | "paddingY" | "lineGap" | "lineSize" | "wrap" |
    "columns" | "minColumnWidth" | "rowHeight">>;
  /** Actual grid column count. */
  readonly columns?: number;
  /** A selected value of -1 means no selection. */
  readonly virtual?: Readonly<{ first: number; rows: number; count: number; selected: number }>;
  readonly part?: DesignPart;
  /** Sampled from the final grid when supported. Never includes glyph text. */
  readonly style?: Readonly<Required<Style>>;
  readonly textCells?: number;
  readonly caption?: "hidden" | "partial" | "full";
  /** Built-in picker state at paint time, when the module supports it. */
  readonly confirmation?: PickerConfirmation;
  readonly reason?: "empty" | "track" | "padding" | "border" | "caption" | "text" | "covered" | "minimum";
  readonly clipped: boolean;
  readonly hidden: boolean;
  readonly disabled: boolean;
  readonly blocked: boolean;
  readonly control: boolean;
  readonly focusable: boolean;
  readonly pointer: boolean;
  readonly focused: boolean;
  /** This clipped control retains keyboard focus for restoration. Enter
   * cannot activate a replacement while no control has focus. */
  readonly focusSuspended?: true;
  readonly captured: boolean;
  readonly pressed: boolean;
}

export interface ViewStats {
  readonly generation: number;
  readonly seen: number;
  readonly controls: number;
  readonly clipped: number;
  readonly disabled: number;
  readonly failed: boolean;
}

/** Detached snapshots. Supply non-sensitive string IDs. No captions,
 * event data, model objects or callbacks are stored. Queries return record
 * indices, or undefined. Omitted draws and ui.inspect leave the frame intact. */
export declare class ViewRecorder {
  readonly records: readonly ViewRecord[];
  readonly stats: ViewStats;
  reset(): void;
  find(id: string): number | undefined;
  /** Recorded Focus target, ignoring capture. Without Focus there are no hits. */
  hit(x: number, y: number): number | undefined;
  /** Fall back to the topmost visible decoration. */
  pick(x: number, y: number): number | undefined;
  parent(index: number): number | undefined;
  firstChild(index: number): number | undefined;
  nextSibling(index: number): number | undefined;
}

export interface DrawOptions extends Bounds {
  /** Record this draw only. Pass focus as well for exact pointer targets. */
  recorder?: ViewRecorder;
  theme?: Theme;
  /** Optionally style the whole tree. Passing theme as well throws TypeError. */
  system?: DesignSystem | DesignSystemOptions;
  focus?: Focus;
}
export interface Geometry extends Required<Bounds> {
  kind: Tree["kind"];
  id?: string;
  depth: number;
}
export type Mode = "rgb" | "indexed" | "mono";
export type LiveAction = "update" | "log" | "finish" | "clear";
export interface LiveOptions {
  /** Use for pipes and non-VT output. Only log and finish produce bytes.
   * Plain output leaves the terminal diff unchanged. Defaults to false. */
  plain?: boolean;
  /** One sanitized line, up to 1 MiB of UTF-8. Only log accepts nonempty text. */
  text?: string;
}

export interface SnapshotSvgOptions {
  /** Draw Braille patterns as vector dots. Defaults to font glyphs. */
  vectorDots?: boolean;
}

export declare class Tidal {
  private constructor();
  /** Defaults to tidal.wasm next to the module. Each instance has separate memory. */
  static create(width: number, height: number,
    wasm?: WasmSource): Promise<Tidal>;
  readonly width: number;
  readonly height: number;
  /** Changes on resize, even across a return to the old dimensions. Undefined after destroy(). */
  readonly sizeRevision: number | undefined;
  /** False for older Wasm builds without the RGB drawing extension. */
  readonly supportsDrawRGB: boolean;
  /** False for older Wasm builds without tidal_snapshot_svg. */
  readonly supportsSnapshotSvg: boolean;
  /** False for older Wasm builds without live output. */
  readonly supportsLive: boolean;
  /** Paint a label, marker and message around an untouched input rectangle. */
  formRow(label: string, options?: FormRowOptions): FormLayout;
  /** Measure without painting. Dimensions in 0..8192. Use height 0 for desired height alone. */
  measureFormRow(width: number, height: number, label: string, options?: FormOptions): FormLayout;
  /** Replace the first row of a clipped local rectangle. At most 64 items and 1 MiB of text. */
  hints(items: readonly HintItem[], options?: HintOptions): HintLayout;
  /** Plan the row at a given width (0..8192) without touching the screen. */
  measureHints(width: number, items: readonly HintItem[], options?: HintStyle): HintLayout;
  /** Snapshot 1..64 shortcuts for one scope. IDs are nonempty strings or safe integers.
   * Chords must be unique, including disabled entries. Captions only change the display.
   * @example
   * const commands = ui.shortcuts([
   *   { id: "save", key: { code: "char", text: "s", ctrl: true }, label: "Save" },
   *   { caption: "↑↓", label: "Move" }
   * ]);
   * const bar = commands.draw(ui, { y: ui.height - 1 });
   * // After a completed click, use bar.actionAt(bar.hit(localX, localY)).
   */
  shortcuts<Id extends ShortcutId = never>(entries: readonly ShortcutEntry<Id>[]): Shortcuts<Id>;
  shortcuts(entries: readonly ShortcutEntry[]): Shortcuts<ShortcutId>;
  readonly supportsHintBar: boolean;
  /** Paint the frame rows in clipped local bounds. At most 64 hints and 1 MiB of UTF-8 including the separator. */
  hintBar(items: readonly HintItem[], options?: HintBarOptions & Bounds): HintBarLayout;
  /** Plan without drawing. Width and height are in 0..8192. */
  measureHintBar(width: number, height: number, items: readonly HintItem[], options?: HintBarOptions): HintBarLayout;
  readonly supportsHintGuide: boolean;
  /** Clear the clipped area and draw full captions for up to 64 hints (1 MiB total UTF-8). */
  hintGuide(items: readonly HintItem[], options?: HintGuideOptions & Bounds): HintGuideLayout;
  /** Measure the same guide without painting. Width and height are in 0..8192. */
  measureHintGuide(width: number, height: number, items: readonly HintItem[], options?: HintGuideOptions): HintGuideLayout;
  /** False on older Wasm builds without layer support. */
  readonly supportsLayers: boolean;
  /** Copy a clipped local rectangle. Pending high-resolution images cannot be captured. */
  captureLayer(bounds?: Bounds): Layer;
  /** Draw without scaling. Preserves the text cursor and skips partial glyphs. */
  drawLayer(layer: Layer, options?: LayerOptions): void;
  /** False for older Wasm builds without tidal_restyle. */
  readonly supportsRestyle: boolean;
  /** Restyle complete glyphs in a clipped local rectangle (default whole area).
   * Preserves text, omitted colors, image cells and the text cursor. */
  restyle(options?: RestyleOptions): void;
  /** Idempotent. Releases the context, text scratch buffer and Wasm instance. */
  destroy(): void;
  /** Terminal cells, not UTF-16 units. */
  measure(value: string): number;
  /** Unicode 17 extended grapheme clusters (UAX #29), independent of cell width.
   * Up to 1 MiB of UTF-8. Rejects lone UTF-16 surrogates. */
  graphemes(value: string): string[];
  /** Longest prefix ending at both a grapheme and display glyph boundary.
   * Defaults to the area width. ellipsis reserves one cell only on overflow.
   * Up to 1 MiB of UTF-8. Rejects lone UTF-16 surrogates. */
  fitText(value: string, limit?: number, options?: { ellipsis?: boolean }): TextFit;
  /** Cells occupied by a prefix of complete glyphs. Defaults to this area’s width. */
  fittedWidth(value: string, limit?: number): number;
  /** Measure up to maxRows. Width defaults to this screen or region. */
  wrappedHeight(value: string, width?: number, options?: { maxRows?: number; wrap?: Wrap }): number;
  /** Paint plain text inside the clipped bounds. Returns rows painted, including blank rows.
   * Cells outside the text stay untouched. */
  wrappedText(value: string, options?: WrappedTextOptions): number;
  /** Sample 1..256 evenly spaced OKLab stops into an independent 1..65536 color palette. */
  colorScale(stops: readonly Color[] | Uint32Array, size: number): Uint32Array;
  /** Keep the background and adjust inks for RGB and xterm indexed color.
   * Throws RangeError if the requested contrast cannot be met. */
  themeFromColors(colors: ThemeColors): Readonly<Required<Theme>>;
  /** Both themePreset and designStyle are available. */
  readonly supportsDesign: boolean;
  themePreset(name: ThemePreset): Readonly<Required<Theme>>;
  designStyle(role: DesignRole, options?: DesignOptions): Required<Style>;
  readonly supportsWorkspace: boolean;
  designSystem(options?: DesignSystem | DesignSystemOptions): DesignSystem;
  /** Bounds are local to a region. Returned positions are absolute. */
  workspacePanel(bounds: Bounds, title: string, system?: DesignSystem | DesignSystemOptions): Required<Bounds>;
  workspaceHeading(bounds: Bounds, heading: WorkspaceHeading, system?: DesignSystem | DesignSystemOptions): void;
  /** Replace the first clipped row with 0..64 complete facts, up to 1 MiB combined UTF-8.
   * Bounds are local to the region. Slots are absolute and in source order. */
  workspaceStatus(bounds: Bounds, facts: readonly WorkspaceStatusFact[],
    system?: DesignSystem | DesignSystemOptions): WorkspaceStatusSlot[];
  workspaceRow(bounds: Bounds, row: WorkspaceRow, system?: DesignSystem | DesignSystemOptions): WorkspaceRowLayout;
  /** Convert sRGB to OKLCH. Grays have zero chroma and hue. */
  oklchFromRGB(rgb: Color): Oklch;
  /** Map to sRGB by reducing chroma. Nonfinite components become zero,
   * lightness and negative chroma are clamped, and hue wraps. */
  oklchToRGB(color: Oklch): Color;
  /** True for in-gamut sRGB colors. Nonfinite components fail. */
  oklchInGamut(color: Oklch): boolean;
  /** End of the contiguous sRGB range from neutral. Zero unless 0 < l < 1.
   * Nonfinite hue means zero degrees. */
  oklchMaxChroma(l: number, h: number): number;
  /** Preview indexed rendering independently of the active color mode. */
  indexedColor(rgb: Color): IndexedColor;
  /** Contrast from 1 to 21 in the current or supplied mode. Null in monochrome. */
  contrastRatio(a: Color, b: Color, mode?: Mode): number | null;
  /** Pick a foreground in the current or supplied mode. Defaults to black and white.
   * Ties and monochrome return dark. */
  ink(bg: Color, dark?: Color, light?: Color, mode?: Mode): Color;
  /** First Unicode simple case-insensitive hit, without normalization. */
  find(label: string | Uint8Array, query: string | Uint8Array): MatchRange | null;
  /** Show context around a nonempty UTF-8 byte range. The label must be valid UTF-8
   * up to 1 MiB. The limit defaults to this area's width and accepts 0..8192 cells.
   * Use drawExcerpt to paint the result with its highlight. */
  excerpt(label: string | Uint8Array, hit: MatchRange, limit?: number): SearchExcerpt;
  /** Paint the highlighted excerpt on the first clipped row and return its layout.
   * Keeps markers, tabs and line breaks separate from adjacent combining marks.
   * @example
   * const label = "build\n保存しました";
   * const hit = ui.find(label, "保存");
   * if (hit) ui.drawExcerpt(label, hit, { y: 1, highlight: { fg: 0xffffff, bg: 0x275691 } });
   */
  drawExcerpt(label: string | Uint8Array, hit: MatchRange, options?: DrawExcerptOptions): SearchExcerpt;
  readonly supportsIndexedAnsiLine: boolean;
  /** Index a copy of one line for repeated draws. The entire input is limited to 1 MiB. */
  indexAnsiLine(value: string | Uint8Array, options?: Pick<AnsiLineOptions, "tabStop">): IndexedAnsiLine;
  /** Width up to the first LF, with SGR skipped and tabs expanded. */
  ansiWidth(value: string | Uint8Array, options?: Pick<AnsiLineOptions, "tabStop">): number;
  /** Draw one line with SGR styling. Other terminal commands are skipped.
   * For visually untrusted input use colors: "plain". Returns cells painted. */
  ansiLine(x: number, y: number, value: string | Uint8Array, options?: AnsiLineOptions): number;
  /** Returns null outside the grid or under a pending high-resolution image.
   * Does not resolve images, advance the diff or draw a frame. */
  cellAt(x: number, y: number): Cell | null;
  /** Requested hidden terminal cursor, in local cells. Null if absent or outside. */
  readonly textCursor: TextCursor | null;
  /** Anchor the terminal cursor on the next render. Throws outside the grid. */
  setTextCursor(x: number, y: number): void;
  /** Clear the anchor only if inside this screen or region. */
  clearTextCursor(): void;
  resize(width: number, height: number): void;
  /** Borrow a clipped drawing area with local coordinates and no frame ownership. */
  region(bounds?: Bounds): Region;
  /** Arrange 1..64 tracks within absolute bounds. Recompute on resize.
   * Bounds must end within 8192 cells. Requested gap is 0..8192 cells. */
  arrange(bounds: Required<Bounds>, axis: "columns" | "rows", gap: number,
    tracks: readonly TrackSpec[]): Arrangement;
  /** Wrap 1..64 measured items in order within absolute bounds ending at or before 8192.
   * Items align at the top of each line. An overwide item fills its own line. */
  flow(bounds: Required<Bounds>, items: readonly FlowItem[], options?: FlowOptions): FlowResult;
  /** Lay out up to 2^32−1 items in absolute cells with constant storage. */
  tiles(area: Required<Bounds>, count: number, options: TileOptions): Tiles;
  /** Absolute geometry only. Pass a Region as bounds or provide an explicit rectangle.
   * Returns null when the anchor is outside or no cells fit. */
  placePopup(bounds: Required<Bounds>, anchor: PopupAnchor, options: PopupOptions): Popup | null;
  /** Create once per table. Destroying this screen closes all of its data grids. */
  dataGrid(options: DataGridOptions): DataGrid;
  /** Copy a unified patch (8 MiB UTF-8, 100,000 rows, 10,000 hunks at most).
   * Destroying this screen also closes its diff views. */
  diffView(patch: string): DiffView;
  /** Create once per multiline editor. Destroying the screen closes all of its editors. */
  textArea(options?: TextAreaOptions): TextArea;
  /** Copy up to 131,072 labels (16 MiB UTF-8 including one NUL separator per label). */
  picker(labels: Iterable<string>, options?: PickerOptions): Picker;
  /** An integer control over 0..maximum (1..2^31−1). Value defaults to 0.
   * Page defaults to one tenth of the travel rounded up. */
  slider(maximum: number, value?: number, page?: number): Slider;
  /** Recognize clicks and drags in one painted region. Reuse between frames. */
  gesture(options?: GestureOptions): Gesture;
  /** Evaluate a timing curve at finite progress, clamped to 0..1. Defaults to CSS ease. */
  ease(progress: number, curve?: Bezier): number;
  /** A scalar timeline driven by your clock. Initial value defaults to 0. */
  transition(initial?: number): Transition;
  /** Both intervals may descend. Use distinct finite endpoints and a positive log domain. */
  scale(domainStart: number, domainEnd: number, rangeStart: number, rangeEnd: number, kind?: ScaleKind): Scale;
  /** Replace the clipped area with a chronological Braille trace. Up to
   * 1,048,576 float32 samples. NaN and infinities leave gaps. */
  trace(values: Float32Array | readonly number[], options?: TraceOptions): TracePlot;
  /** Index up to 1 MiB of UTF-8 once. Width defaults to the screen. Destroying
   * the screen closes all documents created on it. */
  document(text: string, width?: number, options?: DocumentOptions): TextDocument;
  clear(bg?: Color): void;
  fill(x: number, y: number, width: number, height: number, ch?: string, style?: Style): void;
  /** Draws one clipped line and returns its displayed width. */
  text(x: number, y: number, value: string, options?: Style & { maxWidth?: number }): number;
  panel(x: number, y: number, width: number, height: number, colors?: Colors): void;
  /** Braille coordinates, 2 by 4 subpixels per cell. */
  line(x0: number, y0: number, x1: number, y1: number, fg?: Color): void;
  /** value is a fraction clamped to 0..1. */
  progress(x: number, y: number, width: number, value: number, colors?: Colors): void;
  /** Measure the current target without drawing. Bounds are in cells and default
   * to the entire screen or region. Returns null for an empty intersection. */
  measureImage(bounds?: Bounds): ImageMetrics | null;
  /** Map an actual raster (1..65535 per axis) stretched over these cells.
   * Bounds are local to this screen or region. Empty areas return null. */
  paneMap(width: number, height: number, bounds?: Bounds): PaneMap | null;
  /** Draw tightly packed RGB24 (top row first) without committing a frame.
   * Source axes 1..8192, up to 16,777,216 pixels. Bytes are borrowed synchronously. */
  drawRGB(srcWidth: number, srcHeight: number, bytes: Uint8Array | Uint8ClampedArray,
    placement?: RGBPlacement): void;
  /** Erase and lay out a clipped subtree. Defaults to the full screen. */
  draw(node: Tree, bounds?: DrawOptions): void;
  /** Visible, clipped geometry in paint order. Leaves frame and focus unchanged. */
  inspect(node: Tree, bounds?: DrawOptions): Geometry[];
  /** False for old Wasm modules missing color control. */
  setMode(mode: Mode): boolean;
  batch(records: readonly import('./batch.js').BatchRecord[]): void;
  /** Request a full repaint on the next render, e.g. after a dropped frame. */
  invalidate(): void;
  /** Owns its bytes. An unchanged frame has length zero. A switch between
   * destinations (including the default) starts with a full repaint. */
  render(destination?: symbol): Uint8Array;
  /** ANSI relative to a fresh line with wrap disabled. The host owns the
   * display below that line. After a complete frame the cursor returns to
   * the first row. For a managed Node prompt, use runApp({ inlineRows }). */
  renderInline(destination?: symbol): Uint8Array;
  /** Owned bytes for output-only progress. No I/O. Update (default) redraws
   * changed cells, log adds a line above the block, finish keeps the final
   * frame and clear erases the active block. Serialize writes to one stream.
   * For VT, start at a fresh line and leave the last column free. */
  renderLive(action?: LiveAction, options?: LiveOptions): Uint8Array;
  /** Plain grid, LF between rows, spaces retained. Does not consume the next diff. */
  snapshot(): string;
  /** Standalone SVG in the current color mode. Uses viewer fonts and 10 × 20
   * units per cell. Previews pending images as cells without consuming them
   * or advancing the ANSI diff. Throws if unavailable or over 64 MiB. */
  snapshotSvg(options?: SnapshotSvgOptions): string;
}

/** Borrowed drawing area. Primitive and nested region coordinates are local.
 * Nested tree callbacks, inspect() results and Focus bounds remain absolute. */
export declare class Region {
  private constructor();
  /** Screen origin in absolute terminal cells. */
  readonly x: number;
  readonly y: number;
}
export interface Region extends Pick<Tidal,
  "width" | "height" | "supportsDrawRGB" | "supportsRestyle" | "restyle" | "region" | "measure" | "graphemes" | "fitText" | "fittedWidth" | "find" | "excerpt" | "drawExcerpt" | "clear" |
  "supportsLayers" | "captureLayer" | "drawLayer" |
  "supportsHintGuide" | "hintGuide" | "measureHintGuide" |
  "supportsHintBar" | "hintBar" | "measureHintBar" | "supportsDesign" | "themePreset" | "designStyle" |
  "supportsWorkspace" | "designSystem" | "workspacePanel" | "workspaceHeading" | "workspaceStatus" | "workspaceRow" |
  "formRow" | "measureFormRow" | "hints" | "measureHints" | "wrappedHeight" | "wrappedText" | "scale" | "trace" |
  "oklchFromRGB" | "oklchToRGB" | "oklchInGamut" | "oklchMaxChroma" | "indexedColor" |
  "colorScale" | "themeFromColors" | "contrastRatio" | "ink" |
  "supportsIndexedAnsiLine" | "indexAnsiLine" | "ansiLine" | "ansiWidth" | "cellAt" | "textCursor" | "setTextCursor" | "clearTextCursor" |
  "fill" | "text" | "panel" | "progress" | "line" | "drawRGB" | "measureImage" | "paneMap" | "draw" | "inspect"> {}

export interface SeriesPoint {
  /** Projected screen coordinates, before rounding. */
  x: number;
  y: number;
  /** Original zero-based sample index. */
  index: number;
  /** Start a new stroke here, including after a gap. */
  move: boolean;
}
export type ScaleKind = "linear" | "log";
export type ScaleValues = Float64Array | Float32Array | readonly number[];
/** Immutable axis, usable while the screen is open. Values outside the
 * corresponding interval and non-finite values return null, or NaN in a batch. */
export declare class Scale {
  private constructor();
  project(value: number): number | null;
  invert(position: number): number | null;
  /** Domain values in axis order. Default capacity 6, at most 256. */
  ticks(capacity?: number): Float64Array;
  /** Up to 1,048,576 inputs. Returns a new array and preserves indices. */
  projectMany(values: ScaleValues): Float64Array;
  invertMany(positions: ScaleValues): Float64Array;
  /** First closest visible source index in screen space, or null on a miss.
   * xs must be finite and nondecreasing. Duplicate values are allowed. */
  nearest(xs: ScaleValues, position: number): number | null;
  /** Up to four readings per rounded x column in source order. Use axes
   * from the same screen and finite nondecreasing xs. Invalid ys break strokes. */
  points(yScale: Scale, xs: ScaleValues, ys: ScaleValues): SeriesPoint[];
}

export interface DocumentOptions {
  /** Default word for a new document. Reflow keeps the previous mode by default. */
  wrap?: Wrap;
}
export interface DocumentRow extends MatchRange {
  /** Byte after any spaces or line break omitted at the end of this row. */
  next: number;
}
export interface DocumentPosition { row: number; column: number }
export interface DocumentHit extends MatchRange {
  /** Tag of the first span touching this glyph, or zero. */
  tag: number;
}
export interface DocumentSpan extends MatchRange, Style {
  /** Unsigned 32-bit application tag. Defaults to zero. */
  tag?: number;
}
export interface DocumentDrawOptions extends Bounds, Style {
  /** Inherited inside view(document). Explicit fg, bg and attrs take priority. */
  style?: Style;
  /** First wrapped row, zero-based. */
  first?: number;
  /** Overrides styling on whole glyphs. A bare range swaps the base colors.
   * The tag has no effect on hit testing. Empty ranges are allowed. */
  highlight?: DocumentSpan;
}

/** Read-only indexed text. All offsets are UTF-8 bytes at Unicode scalar
 * boundaries. Ranges are half-open. Positions are zero-based terminal cells. */
export declare class TextDocument {
  private constructor();
  readonly text: string;
  readonly byteLength: number;
  readonly rows: number;
  readonly width: number;
  readonly wrap: Wrap;
  /** Change the wrap width (0..8192), preserving spans. Zero hides all rows.
   * Returns the new row count. */
  reflow(width: number, options?: DocumentOptions): number;
  row(row: number): DocumentRow | null;
  /** Interior offsets map to a glyph's start. Hidden and empty documents return null. */
  locate(offset: number): DocumentPosition | null;
  /** Both halves of a wide glyph return its full range. Blank margins return null. */
  hit(column: number, row: number): DocumentHit | null;
  /** Replace all styles with up to 65,536 sorted non-overlapping, nonempty spans.
   * The first span touching a glyph styles it in full. Pass [] to clear. */
  setSpans(spans: readonly DocumentSpan[]): void;
  /** Accepts either direction, expands to whole display glyphs and CRLF.
   * An empty selection snaps to the left boundary. */
  selection(anchor: number, cursor: number): MatchRange;
  selectedText(anchor: number, cursor: number): string;
  /** Unicode simple case folding. Returns exact, non-overlapping byte ranges.
   * Query up to 512 UTF-8 bytes. Default limit 4096. Resume at the last end. */
  find(query: string, options?: { start?: number; limit?: number }): MatchRange[];
  /** Paint visible rows without reflow or clearing. Returns rows painted. */
  draw(area: Tidal | Region, options?: DocumentDrawOptions): number;
  /** Release early. Safe to call more than once. */
  destroy(): void;
}

export interface PickerOptions {
  /** Enable independent checks, retained when filtering. Default false. */
  multiple?: boolean;
}
/** Older workspace modules fall back to system.theme without picker part patches. */
export interface PickerDrawOptions extends TextAreaDrawOptions {}
export type PickerConfirmation = "current" | "checked" | "pendingPaste" | "rejected"
  | "tooSmall" | "stale" | "noMatches" | "unreadable";
export type PickerEffect =
  | { type: "ignored" | "changed" | "cancelled" | "rejected" }
  | { type: "chosen"; index: number }
  | { type: "confirmed"; indices: number[] };
/** Searchable list with zero-based source indices. Checks require multiple: true. */
export declare class Picker {
  /** True when this picker can apply individual design system parts. */
  readonly supportsStyled: boolean;
  /** Older Wasm modules lack this query. Both getters below then throw. */
  readonly supportsConfirmation: boolean;
  /** Outcome of plain Enter before host focus, disabled and validation rules.
   * Reading this property leaves selection, checks and query untouched. */
  readonly confirmation: PickerConfirmation;
  /** True for current or checked. Commit only on chosen, confirmed or onActivate. */
  readonly canConfirm: boolean;
  private constructor();
  readonly multiple: boolean;
  /** Enable F3 to review checked rows in multiple mode. Off by default.
   * Enabling requires a matching Wasm. Redraw after opening or leaving review. */
  setReviewEnabled(enabled: boolean): void;
  /** True while reviewing checked rows. False on older Wasm. */
  readonly reviewing: boolean;
  /** Number of matches, or rows in the review when it opened. */
  readonly count: number;
  /** Filter text, at most 1,024 UTF-8 bytes. */
  readonly query: string;
  /** Highlighted source index, or null when no labels match. */
  readonly selected: number | null;
  readonly checkedCount: number;
  /** Snapshot in source order, including checks hidden by the filter. */
  readonly checked: number[];
  isChecked(index: number): boolean;
  /** A change during review returns to search. Redraw after that switch. */
  setChecked(index: number, checked?: boolean): void;
  /** Clear the query, highlight position and all checks. */
  reset(): void;
  /** Pass absolute pointer coordinates and complete paste events. Commit only
   * on chosen or confirmed. In a view(), the equivalent is onActivate. */
  handle(event: InputEvent): PickerEffect;
  draw(area: Tidal | Region, options?: PickerDrawOptions): void;
  cancelPointer(): void;
  /** Safe to repeat. The owning screen releases remaining pickers. */
  destroy(): void;
}

export interface TextAreaOptions {
  /** Plain Unicode with tabs, LF or CRLF. The cursor starts at the end. */
  value?: string;
  /** UTF-8 byte limit, 1..1,048,576. Default 65,536. */
  maxBytes?: number;
  /** Soft wrapping without added line breaks. Default null scrolls horizontally. */
  wrap?: Wrap | null;
}
export interface TextAreaFindOptions {
  /** Search before the selection and put the caret at the left. */
  backward?: boolean;
  /** Unicode simple case folding. Default false. */
  ignoreCase?: boolean;
  /** Wrap once at the document edge. Default true. */
  wrap?: boolean;
}
export interface TextAreaDrawOptions extends Bounds {
  /** Defaults to true. */
  focused?: boolean;
  theme?: Theme;
  /** Use a design system instead of theme. */
  system?: DesignSystem | DesignSystemOptions;
  /** Hide the caret and apply disabled styling. The host still routes input. */
  disabled?: boolean;
}
export interface TextAreaState {
  /** Zero-based logical line and terminal cell column, independent of soft wrapping. */
  row: number;
  column: number;
  lineCount: number;
  /** Half-open UTF-8 byte range. These are not JavaScript string indices. */
  selectionStart: number;
  selectionEnd: number;
}
export type TextAreaEffect = "ignored" | "moved" | "edited" | "rejected";
/** Multiline editing follows Unicode 17 extended grapheme clusters. */
export type TextAreaSubmissionState = "ready" | "rejected";

export declare class TextArea {
  private constructor();
  /** True for native styled drawing. Older workspace modules use restyle when available. */
  readonly supportsStyled: boolean;
  /** Replaced on value assignment. Undefined after destruction. */
  readonly inputKey: symbol | undefined;
  /** Assignment resets history, selection and the editor's private clipboard. */
  value: string;
  /** "word" prefers breaks after ASCII spaces and tabs. "prose" adds East Asian
   * break opportunities. "glyph" wraps by grapheme. All modes preserve spaces.
   * Set null to scroll horizontally. Redraw before pointer input. */
  wrap: Wrap | null;
  /** Editable rows including space for the caret, without moving the viewport.
   * Width 0..8192 cells. Optional maxRows 0..4294967295. */
  heightForWidth(width: number, maxRows?: number): number;
  readonly state: TextAreaState;
  /** Content token local to this editor. Undo and redo restore previous tokens. */
  readonly revision: bigint;
  /** True when the current revision differs from the saved one. */
  readonly modified: boolean;
  /** Record a successful save of this editor's revision (default current).
   * Returns false for invalid tokens, including those from before a value assignment. */
  markSaved(revision?: bigint): boolean;
  /** Select the next literal match as whole grapheme clusters, including CRLF. Limit 512 UTF-8 bytes.
   * Returns false on a miss or empty query, preserving the selection. */
  find(query: string, options?: TextAreaFindOptions): boolean;
  /** JS delivers whole pastes. A rejected key or paste blocks submission even via view(). */
  readonly submissionState: TextAreaSubmissionState;
  /** True when ready. Always false after destroy(). */
  readonly canSubmit: boolean;
  /** Read in the submit callback. Returns null after rejection. An empty string is valid. */
  submission(): string | null;
  /** Clear a rejection without editing or saving. Returns true only when one was cleared. */
  acknowledgeRejection(): boolean;
  /** Selected text in document order, or an empty string at a caret. */
  readonly selectedText: string;
  /** UTF-8 byte offsets, like a search match. Expands to whole grapheme clusters in either direction.
   * A single offset places the caret on the left. Invalid offsets throw without changing selection. */
  selectBytes(anchor: number, cursor?: number): void;
  /** Zero-based logical row and cell column, clamped to the document. Pass true to retain the anchor. */
  moveTo(row: number, column: number, extend?: boolean): void;
  /** Replace the selection or insert at the cursor. Invalid edits throw without changing the text. */
  insert(text: string): void;
  /** Absolute screen pointer coordinates. Pass a complete paste as one event. */
  handle(event: InputEvent): TextAreaEffect;
  /** Paint using bounds local to the screen or region. Also accepts view() bounds. */
  draw(area: Tidal | Region, options?: TextAreaDrawOptions): void;
  /** Ignore an unfinished terminal paste without changing the draft or selection. */
  cancelPaste(): void;
  /** End a drag without changing the selection. */
  cancelPointer(): void;
  /** Safe to call more than once. The owning screen releases remaining editors. */
  destroy(): void;
}

export interface DiffInfo {
  readonly files: number;
  readonly hunks: number;
  readonly additions: number;
  readonly deletions: number;
  /** Unified row count including headers and notes. */
  readonly rows: number;
  /** Zero-based unified row and hunk indices. */
  readonly selected: number | null;
  readonly hunk: number | null;
  /** Actual layout after drawing. Split needs at least 72 columns. */
  readonly split: boolean;
  /** Horizontal offset in display cells. */
  readonly offset: number;
}

export interface DiffRow {
  readonly index: number;
  readonly kind: "header" | "context" | "added" | "removed" | "note";
  /** Raw row content without the source marker or line ending. May contain controls or NUL. */
  readonly text: string;
  /** Untrusted patch label. Validate before filesystem use or terminal output. */
  readonly path: string;
  /** Zero-based hunk index. */
  readonly hunk: number;
  /** One-based source line numbers, null on an absent side. */
  readonly oldLine: number | null;
  readonly newLine: number | null;
}

export interface DiffDrawOptions extends Bounds {
  /** Use "dusk" for syntax colors, inline edits and a hunk overview. */
  theme?: Theme | "dusk";
}

export declare class DiffView implements ViewController {
  private constructor();
  readonly info: DiffInfo;
  readonly selectedRow: DiffRow | null;
  /** Zero-based row opposite the selection in a split replacement, or null. */
  readonly pairedIndex: number | null;
  /** Copy a unified row without moving. Returns null outside the patch. */
  row(index: number): DiffRow | null;
  setSplit(enabled: boolean): void;
  /** Select a zero-based unified row. An invalid index leaves the selection alone. */
  selectRow(index: number): boolean;
  /** Hit-test absolute screen cells against the last successful draw. */
  selectAt(x: number, y: number): boolean;
  /** Wrap once, ignoring case. Redraw on a hit or miss. */
  find(query: string, backwards?: boolean): boolean;
  clearMatch(): void;
  /** Keyboard navigation. For raw pointer events call selectAt explicitly. */
  handle(event: InputEvent): boolean;
  /** Bounds are local to this screen or region. */
  draw(area: Tidal | Region, options?: DiffDrawOptions): void;
  destroy(): void;
}

export interface DataGridOptions {
  /** Logical rows, 0..4,294,967,295. The host owns the records. */
  rows?: number;
  /** 1..256 columns. Each width is 1..8192 terminal cells, excluding separators. */
  widths: readonly number[] | Uint32Array;
  /** Keep these leading columns visible when enough space is available. */
  frozen?: number;
}
export interface DataGridDrawOptions extends Bounds {
  /** One label per configured column. Omit for blank headers. */
  headers?: readonly string[];
  /** Called synchronously in row-major order for visible cells only. */
  cell(row: number, column: number): string;
  /** One alignment per configured column. Default left. */
  alignments?: readonly ("left" | "center" | "right")[];
  /** Grid colors. The renderer chooses attributes for selection and focus. */
  theme?: Theme;
  /** Defaults to true. */
  focused?: boolean;
}
export type DataGridOrder = "none" | "ascending" | "descending";
/** Snapshot. Selection ends are exclusive. An empty grid has no selection. */
export interface DataGridState {
  rows: number; columns: number; frozen: number;
  row: number; column: number;
  rowStart: number; rowEnd: number;
  columnStart: number; columnEnd: number;
  sortColumn: number | null; order: DataGridOrder;
  dragging: boolean;
}
export interface DataGridSpan {
  column: number;
  x: number;
  width: number;
  /** Absolute separator column, null at a clipped edge. */
  separator: number | null;
}
/** Absolute screen coordinates, including when drawing inside a region.
 * The real data rows in view are [first, end). */
export interface DataGridFrame {
  first: number;
  end: number;
  /** Actual number frozen after fitting the active column. */
  frozen: number;
  spans: DataGridSpan[];
  header: Required<Bounds>;
  body: Required<Bounds>;
  track: Required<Bounds>;
  thumb: Required<Bounds>;
}
export type DataGridEffect =
  | { type: "ignored" }
  | { type: "handled" }
  | { type: "changed" }
  | { type: "activate"; row: number; column: number }
  | { type: "sort"; column: number; order: "ascending" | "descending" }
  | { type: "resized"; column: number; width: number };
export declare class DataGrid {
  private constructor();
  readonly state: DataGridState;
  /** Absolute screen cells for the current cursor, or null without a valid, visible layout. */
  cursorBounds(): Required<Bounds> | null;
  /** Call after replacing or reordering records, even when the count stays the same. */
  setRows(rows: number): void;
  /** Add rows at the end, preserving selection, drags and old pointer targets until redraw. */
  appendRows(additional: number): void;
  /** Roll back an active drag without changing a committed selection. True if a redraw is needed. */
  cancelDrag(): boolean;
  freeze(columns: number): void;
  /** Zero-based. Pass true to extend the current selection. */
  select(row: number, column: number, extend?: boolean): void;
  /** Publish the sort marker after sorting the records in the host. */
  setSort(column: number, order: DataGridOrder): void;
  setWidth(column: number, width: number): void;
  width(column: number): number;
  /** Pointer events use absolute screen coordinates. Only ignored is unhandled. */
  handle(event: InputEvent): DataGridEffect;
  /** Roll back a drag without committing. Forward this from custom view controllers. */
  cancelPointer(): void;
  /** Paint and publish pointer targets. Bounds are local to area. */
  draw(area: Tidal | Region, options: DataGridDrawOptions): DataGridFrame;
  /** Paint custom content synchronously. Throw to abandon the frame. */
  withLayout(area: Tidal | Region, paint: (frame: DataGridFrame) => void,
    bounds?: Bounds): DataGridFrame;
  /** Idempotent. The owning screen also releases all remaining grids on destroy. */
  destroy(): void;
}

/** Pack up to 1,048,576 labels and 64 MiB of UTF-8 once. Queries use Unicode
 * simple case folding and take up to 512 UTF-8 bytes. No terminal required. */
export declare class FilterIndex {
  private constructor();
  static create(labels?: Iterable<string | Uint8Array>, wasm?: WasmSource): Promise<FilterIndex>;
  readonly length: number;
  /** Copy one label and return its zero-based row index. */
  append(label: string | Uint8Array): number;
  /** Reset the row count, retaining storage for reuse. */
  clear(): void;
  /** Search a packed row without re-encoding it. Returns UTF-8 byte offsets. */
  find(row: number, query: string | Uint8Array): MatchRange | null;
  /** Return original matching row indices in input order, starting at first
   * (inclusive, default 0). Pass the pre-append length for a stable query. */
  filter(query: string | Uint8Array, first?: number): Uint32Array;
  /** Fill as many matches as fit. Returns the total even when output is short.
   * Search only [first, length). The unused suffix of output is untouched. */
  filterInto(query: string | Uint8Array, output: Uint32Array, first?: number): number;
  /** Drop the private Wasm instance and storage. Safe to call twice. */
  destroy(): void;
}

/** Zero-based sample indices [first, end). */
export interface SampleRange { first: number; end: number }
export interface TraceExtent { min: number; max: number }
export interface TraceOptions extends Bounds {
  /** Omit for automatic finite bounds. Equal bounds draw a centered line. */
  extent?: TraceExtent | null;
  style?: Style;
  /** Style for the entire selected band, including gaps. Defaults to reverse. */
  selected?: Style;
  highlight?: SampleRange | null;
  /** Sync to this lane and use the brush's selection instead of highlight. */
  brush?: Brush;
}

/** Snapshot of geometry on the creating screen. Does not retain the samples.
 * Coordinates are absolute even when drawing in a region. Dots are 2 × 4
 * per cell. Query while the screen is open. */
export declare class TracePlot {
  private constructor();
  readonly area: Readonly<Required<Bounds>>;
  readonly count: number;
  readonly extent: Readonly<TraceExtent> | null;
  /** Sample bucket for a cell, including any missing measurements. */
  at(x: number, y: number): SampleRange | null;
  dotAt(x: number, y: number): SampleRange | null;
  /** Absolute cell rectangle for a sample or range of samples. */
  band(index: number): Required<Bounds> | null;
  selection(range: SampleRange | null): Required<Bounds> | null;
  /** Absolute Braille dot for a visible finite sample. */
  dot(index: number, value: number): { x: number; y: number } | null;
  /** Value at the center of an absolute cell row. */
  valueAt(y: number): number | null;
  valueAtDot(y: number): number | null;
}

/** Immutable cubic timing curve from (0,0) to (1,1), shared across screens.
 * X controls lie in 0..1. Y controls may overshoot up to magnitude 65536. */
export declare class Bezier {
  private readonly _brand: never;
  constructor(x1: number, y1: number, x2: number, y2: number);
  readonly x1: number;
  readonly y1: number;
  readonly x2: number;
  readonly y2: number;
  static readonly linear: Bezier;
  static readonly ease: Bezier;
  static readonly easeIn: Bezier;
  static readonly easeOut: Bezier;
  static readonly easeInOut: Bezier;
}
export interface TransitionSample { value: number; active: boolean }
/** Use monotonic seconds while the creating screen is open. Initial and
 * target values must be finite with magnitude at most 1e100. */
export declare class Transition {
  private constructor();
  /** Redirect from the current value. Repeating the same target, duration
   * and curve preserves the timeline. A duration of zero snaps. */
  retarget(now: number, target: number, duration: number, curve?: Bezier): void;
  /** Completion or reduced motion settles at the target without replay. */
  sample(now: number, reducedMotion?: boolean): TransitionSample;
}

export type PaneMode = "free" | "inside" | "clamp";
export interface PanePoint { x: number; y: number }
/** Geometry for one painted pane. Query while the creating screen is open.
 * Cell and raster origins are zero. Centers are at n + 0.5. */
export declare class PaneMap {
  private constructor();
  readonly area: Readonly<Required<Bounds>>;
  readonly width: number;
  readonly height: number;
  /** Raster coordinates to absolute fractional cells, without clipping. */
  project(x: number, y: number): PanePoint;
  /** Absolute fractional cells to raster. Default free extends the plane.
   * Inside rejects misses. Clamp keeps a drag within the half-open raster. */
  unproject(x: number, y: number, mode?: PaneMode): PanePoint | null;
  /** Use the reported pixel center, or the cell center. Default inside.
   * Returns null for cancelled releases and after a screen resize. */
  pointer(event: MouseEvent, mode?: PaneMode): PanePoint | null;
}

export type BrushEffect = "ignored" | "preview" | "changed" | "cancelled";
export interface GestureOptions {
  /** Time from the previous release to a new press. Default 400. Zero disables grouping. */
  repeatMs?: number;
  /** Maximum same-cell movement per axis, in pixels. Default 3. */
  slopPx?: number;
}
export type GestureEffect = "ignored" | "pressed" | "dragged" | "clicked" | "released" | "cancelled";
export declare class Gesture {
  private constructor();
  readonly held: boolean;
  readonly dragging: boolean;
  /** 1 to 3 on pressed and clicked. A drag clears the count. */
  readonly clicks: number;
  /** Supply the current visible region. A resize or change in geometry breaks the sequence. */
  sync(area: Tidal | Region): "ignored" | "cancelled";
  /** Supply absolute events and a monotonic, nonnegative safe integer in milliseconds.
   * A released drag can end outside the area or without any intervening move. */
  handle(event: InputEvent, nowMs: number): GestureEffect;
  cancel(): "ignored" | "cancelled";
  cancelPointer(): void;
}
export type SliderEffect = BrushEffect;
export type SliderAxis = "columns" | "rows";
export interface SliderDrawOptions extends Bounds {
  /** Columns increase rightwards (default), rows upwards. */
  axis?: SliderAxis;
  focused?: boolean;
  theme?: Theme;
}
/** Keep one per track. Use view(slider, { id }) for a horizontal control.
 * Query value or fraction after dispatch, including during a live preview. */
export declare class Slider {
  private constructor();
  readonly maximum: number;
  readonly value: number;
  readonly page: number;
  readonly fraction: number;
  readonly dragging: boolean;
  /** Replace the value and abandon any drag. */
  set(value: number): void;
  /** Publish the hit area for a custom painter. A geometry change rolls back a drag. */
  sync(area: Tidal | Region, axis?: SliderAxis): "ignored" | "cancelled";
  /** Paint the rail and thumb and sync the visible track. */
  draw(area: Tidal | Region, options?: SliderDrawOptions): "ignored" | "cancelled";
  /** Pass keys when focused, absolute pointer events including captured
   * releases outside the track, and focus loss. Redraw on non-ignored results. */
  handle(event: InputEvent): SliderEffect;
  cancel(): "ignored" | "cancelled";
  cancelPointer(): void;
}
/** Keep one per timeline. Pass brush.range as highlight on related lanes. */
export declare class Brush {
  /** Includes any live preview. Both range and cursor are null without a selection. */
  readonly range: SampleRange | null;
  readonly cursor: number | null;
  readonly dragging: boolean;
  /** For a custom lane, or before an initial set. trace normally syncs automatically. */
  sync(area: Tidal | Region, count: number): SampleRange | null;
  /** After trace or sync, clamp to available samples. Pass null to clear. */
  set(range: SampleRange | null): void;
  /** Set [first,end). True puts the active cursor on first for Shift+arrow. */
  setDirectional(first: number, end: number, reverse: boolean): void;
  /** Route absolute mouse events, including captured drags outside the lane.
   * Forward keyboard events to the active lane. Only ignored is unhandled. */
  handle(event: InputEvent): BrushEffect;
  /** Roll back an active drag on lost capture or source replacement. */
  cancel(): "cancelled" | "ignored";
  cancelPointer(): void;
}

export interface SplitOptions {
  /** Default columns (left/right). Rows divide top/bottom. */
  axis?: "columns" | "rows";
  /** Minimum sizes in cells, 1..8192 each. Both default to 1. */
  minFirst?: number;
  minSecond?: number;
  /** First pane's starting share, 1..99. Default 50. */
  initialPercent?: number;
  /** Pane to show when both minima and the divider cannot fit. Default first. */
  narrow?: "first" | "second";
}
export interface SplitAreas { first: Region; divider: Region; second: Region }
/** Keep one per movable divider. Uses the supplied screen's Wasm instance. */
export declare class Split {
  /** First pane's share in basis points, 1..9999. Set 0 for initialPercent.
   * Assigning a position discards drag state until the next layout. */
  position: number;
  readonly dragging: boolean;
  /** Returns clipped drawing regions with absolute origins. Call each frame. */
  layout(area: Tidal | Region, options?: SplitOptions): SplitAreas;
  /** True if consumed. Pass all pointer, paste and focus events and Escape.
   * Enable keyboard resizing on one divider with focused=true. */
  handle(event: InputEvent, focused?: boolean): boolean;
  /** Restore the pre-drag position, e.g. when opening a dialog. */
  cancelPointer(): void;
}

export type KeyCode = "char" | "enter" | "tab" | "escape" | "backspace" |
  "up" | "down" | "left" | "right" | "home" | "end" | "page_up" | "page_down" |
  "insert" | "delete" | "f1" | "f2" | "f3" | "f4" | "f5" | "f6" | "f7" |
  "f8" | "f9" | "f10" | "f11" | "f12";
export interface Modifiers { ctrl: boolean; alt: boolean; shift: boolean }
export interface KeyEvent extends Modifiers {
  type: "key";
  code: KeyCode;
  /** Unicode scalar for char, empty string for other keys. */
  text: string;
}
export interface MouseEvent extends Modifiers {
  type: "mouse";
  /** Unpressed hover events have kind "move" and button "none". */
  kind: "press" | "release" | "move";
  /** A resize interrupted a left drag. Cancel the gesture without committing on release. */
  cancelled?: true;
  button: "left" | "middle" | "right" | "none" | "wheel_up" | "wheel_down" | "wheel_left" | "wheel_right";
  /** Absolute zero-based terminal cell coordinates. */
  x: number;
  y: number;
  /** Confirmed pixel mode only. Absolute zero-based screen pixels and measured cell size. */
  pixel?: { x: number; y: number; cellWidth: number; cellHeight: number };
}
export interface FocusEvent { type: "focus"; focused: boolean }
/** Reject the entire paste if truncated. Node flags malformed UTF-8 this way too. */
export interface PasteEvent { type: "paste"; text: string; truncated: boolean }
export type InputEvent = KeyEvent | MouseEvent | FocusEvent | PasteEvent;
export interface Controls { stop(): void; redraw(): void }
export interface Frame extends Controls {
  /** One more draw at 1..240 fps (default 60). The fastest request wins.
   * Returns false outside this draw, after stop, on blur or with reduced motion. */
  requestFrame(fps?: number): boolean;
  readonly reducedMotion: boolean;
  /** Reported by the terminal when measured, or provided explicitly by sixelCell. */
  readonly cellPixels?: { readonly width: number; readonly height: number };
  /** Seconds since start. */
  time: number;
  /** Seconds since last draw. */
  delta: number;
  focused: boolean;
}
/** Draw cells first. The session serializes asynchronous image writes. */
export interface Overlay {
  begin?(): void;
  /** Finalize placements after drawing and before committing the ANSI grid. */
  prepare?(ui: Tidal): void;
  invalidate?(): void;
  present(write: (chunk: Uint8Array) => Promise<void>): Promise<unknown>;
  close(write: (chunk: Uint8Array) => Promise<void>): Promise<unknown>;
}
export interface AppOptions {
  /** Upgrade drawRGB and PixelSurface.drawTo in Node. Default "cells".
   * "auto" selects direct local Kitty/Ghostty on stdout. Stderr uses cells.
   * "kitty" and "sixel" require matching Wasm and exclusive overlay ownership. */
  images?: "cells" | "auto" | "kitty" | "sixel";
  /** Required with images: "sixel". Fixed pixels per cell, each 1..256.
   * Full-screen only. Leave measureCells and mousePixels off. */
  sixelCell?: { width: number; height: number };
  overlay?: Overlay;
  /** Coalesce redraws independently of input batches. Default 0 (uncapped). */
  maxRedrawFps?: number;
  /** Synchronous. runApp owns render(), resize() and destroy(). */
  draw(ui: Tidal, frame: Frame): void;
  /** Synchronous. During startup and resize, keys, paste and focus wait for the new layout.
   * Stale pointer reports and Enter after a discarded left press are ignored until repaint. */
  onEvent?(event: InputEvent, controls: Controls): void;
  /** Synchronous. Called once for an allocated screen after session cleanup,
   * before destruction, including on failure. A draw may never have completed. */
  onDispose?(ui: Tidal): void;
  /** 0 for event-driven updates (default), or integer 1..240. */
  fps?: number;
  /** Suppress requestFrame, leaving explicit periodic fps unchanged.
   * Defaults to TIDAL_REDUCED_MOTION or REDUCE_MOTION in Node. */
  reducedMotion?: boolean;
  /** Color policy. Falls back to NO_COLOR and TERM when omitted. */
  mode?: Mode;
  /** Set false when Ctrl+C belongs to the application. */
  quitOnCtrlC?: boolean;
  /** Cancel the session and restore the terminal. Already-aborted signals skip setup. */
  signal?: typeof globalThis extends { AbortSignal: { prototype: infer Signal } } ? Signal : never;
  /** Allow an isolated Ctrl+C after 500 ms of paste silence to stop a CLI. Default false. */
  interruptPaste?: boolean;
  /** Use stdin with stdout (default) or stderr. Both selected streams must be TTYs. */
  terminal?: "stdio" | "stderr";
  /** 0 (default) uses the alternate screen. On Linux and macOS, 1..8192
   * caps a prompt at the terminal height. Start on a fresh line with the
   * space below available for clearing. No mouse tracking or overlays.
   * Automatic images use cells. Only the first row supports the IME cursor. */
  inlineRows?: number;
  /** Auto tries nonblocking Linux TTY output. For a wrapped Node Writable,
   * use stream and forward write callbacks. A reset timeout rejects runApp. */
  terminalOutput?: "auto" | "stream";
  /** Standalone Linux foreground CLI only. Restore before an external SIGTSTP
   * and repaint after foreground resume. Requires exclusive direct terminal
   * ownership and full-screen cells without probes or overlays. Default false. */
  jobControl?: boolean;
  /** Skip periodic animation frames while this returns false. */
  animating?(): boolean;
  /** Request mouse buttons, wheel and drags. */
  mouse?: boolean;
  /** Probe the terminal cell size at startup and on resize. Default false. */
  measureCells?: boolean;
  /** Opt into negotiated pixel coordinates and cell measurement. Requires mouse: true.
   * Auto detects direct local Kitty on stdout. Explicit modes specify the terminal's
   * origin (zero-based for Kitty, one-based for xterm). Default "off". */
  mousePixels?: "off" | "auto" | "zero-based" | "one-based";
  /** Also request unpressed motion. Requires mouse: true. Default false. */
  hover?: boolean;
  /** Request terminal focus reports without filtering input. */
  focus?: boolean;
  /** Request focus reports and ignore keys, paste and mouse while blurred.
   * Drag and release require a matching press since focus returned. Focus
   * notifications and built-in Ctrl+C termination remain active. Default false. */
  focusedInput?: boolean;
  /** Limit retained bytes per paste. Default 65536, maximum 1 MiB. */
  maxPasteBytes?: number;
  wasm?: WasmSource;
}
/** Node-only. Requires an exclusive interactive terminal. */
export declare function runApp(options: AppOptions): Promise<void>;
