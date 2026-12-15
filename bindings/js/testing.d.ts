import type { AppOptions, Cell, InputEvent, KeyCode, Modifiers, SnapshotSvgOptions, TextCursor } from "./index.js";

export interface TestOptions extends Pick<AppOptions,
  "draw" | "onEvent" | "onDispose" | "mode" | "overlay" | "wasm" | "quitOnCtrlC" | "focusedInput" | "inlineRows" | "maxPasteBytes"> {
  /** Defaults to false independently of the environment. */
  reducedMotion?: boolean;
  width?: number;
  /** Terminal height before the optional inlineRows cap. */
  height?: number;
}
export interface TestFrame {
  /** Full grid. LF between rows, trailing spaces preserved. */
  text: string;
  rows: string[];
  /** Owned text diff. Does not include image protocol data. */
  ansi: Uint8Array;
  /** Number of bytes passed to the image sink during this frame. */
  imageBytes: number;
  time: number;
  /** Highest accepted requestFrame rate in this draw, or 0 for none. */
  requestedFps: number;
}
/** Node. No scheduler or terminal. Accepts decoded events or VT bytes. */
export declare class TestScreen {
  private constructor();
  static create(options: TestOptions): Promise<TestScreen>;
  readonly stopped: boolean;
  /** True on invalidation or an accepted frame request. No timer runs. */
  readonly pending: boolean;
  /** Inspect the current grid between frames without repainting. */
  cellAt(x: number, y: number): Cell | null;
  /** Inspect the current grid without drawing. To preview queued images
   * before overlay presentation, use ui.snapshotSvg() at the end of draw. */
  snapshotSvg(options?: SnapshotSvgOptions): string;
  /** Inline prompts report cursor anchors on the first row only. */
  readonly textCursor: TextCursor | null;
  resize(width: number, height: number): void;
  dispatch(event: InputEvent): void;
  /** Decode one terminal read synchronously. Partial reports continue in the next call. */
  feed(bytes: Uint8Array): void;
  /** Expire a pending input sequence, e.g. a lone Escape. Does not advance frame time. */
  timeout(): void;
  /** One Unicode scalar or a named key such as "page_down". */
  press(key: Exclude<KeyCode, "char"> | (string & {}), modifiers?: Partial<Modifiers>): void;
  paste(text: string, truncated?: boolean): void;
  /** Advance the manual clock by delta seconds (default 0) and draw exactly once. */
  render(delta?: number): Promise<TestFrame>;
  /** Close placements and release the grid. Destroy externally owned resources separately. */
  close(): Promise<void>;
}
