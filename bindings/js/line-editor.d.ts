import type { Color, Colors, InputEvent, Theme, Tidal } from "./index.js";

export type LineEditError = "control" | "unicode" | "truncated" | "too_long";
export interface LineEditorOptions {
  /** A single line of committed Unicode text. */
  value?: string;
  /** UTF-8 bytes, 1–65536. Default 8192. */
  maxBytes?: number;
  /** 0–256 snapshots, default 64. Also capped at floor(1 MiB / maxBytes). */
  historyLimit?: number;
}
export interface LineEditorView extends Colors {
  /** Automatically inherited inside view(editor). Individual color options take priority. */
  theme?: Theme;
  /** Local terminal cells, relative to the screen or region. */
  x?: number;
  y?: number;
  width?: number;
  /** Hides the caret when false. The host decides whether to dispatch input. */
  focused?: boolean;
  placeholder?: string;
  placeholderFg?: Color;
  selectionFg?: Color;
  selectionBg?: Color;
  cursorFg?: Color;
  cursorBg?: Color;
}

/** Single line, with UTF-16 offsets snapped to grapheme boundaries. */
export declare class LineEditor {
  /** Check a committed line with the same Unicode rules as assignment.
   * maxBytes defaults to 8192 and must be in 1..65536. */
  static isValid(text: string, maxBytes?: number): boolean;
  constructor(options?: LineEditorOptions);
  /** Replaced when setting value. Stable across edits, undo and redo. */
  readonly inputKey: symbol;
  /** Compare only on this editor. Changes on assignment, accepted edits,
   * undo and redo. Moving, selecting and rejected edits keep it stable. */
  readonly revision: bigint;
  /** Setting value resets the selection, cursor and undo history. Invalid text throws and blocks submission. */
  value: string;
  readonly cursor: number;
  readonly anchor: number;
  readonly selectedText: string;
  readonly lastError: LineEditError | null;
  /** False after a rejected edit or truncated paste until a successful edit,
   * undo, redo or value assignment. Navigation alone never clears this guard. */
  readonly canSubmit: boolean;
  /** Requires UTF-16 offsets at grapheme boundaries. Omitting cursor collapses selection. */
  select(anchor: number, cursor?: number): void;
  selectAll(): void;
  /** Replaces the selection, preserving the previous value and selection on failure. */
  insert(text: string): boolean;
  clearHistory(): void;
  undo(): boolean;
  redo(): boolean;
  /** True when consumed. Inspect lastError to distinguish a rejected edit.
   * Shift extends the selection from its anchor. A left drag uses the last
   * drawn row, including a final movement on a non-cancelled release.
   * Use absolute screen cells for mouse input, including after drawing
   * in a region. Moving, resizing or blurring the field ends the drag. */
  handle(event: InputEvent): boolean;
  /** Stop dragging without changing the selection. */
  cancelPointer(): void;
  draw(ui: Pick<Tidal, "width" | "height" | "measure" | "fill" | "text">, view?: LineEditorView): void;
}

/** Sends 1–16384 bytes of UTF-8 text only to the supplied writer. */
export declare function copyText(text: string, write: (text: string) => unknown): Promise<void>;
/** Build a clipboard-only OSC 52 sequence. Never sent automatically. */
export declare function osc52(text: string): Uint8Array;
