import type { Tidal, InputEvent } from "./index.js";
import type { ImageDeck } from "./attachments.js";

export type EntryKind = "message" | "tool" | "diff" | "note";
export type EntryState = "waiting" | "running" | "done" | "error";
export interface SessionRecord {
  id?: string;
  agent?: string;
  title?: string;
  kind?: EntryKind;
  state?: EntryState;
  /** Numbered slot, starting at 1. Pass null to detach an earlier image. */
  image?: number | null;
  /** Host-assigned deck ID for a capture. A new image without a key selects a live slot. */
  imageKey?: string;
}
export type SessionUpdate = SessionRecord & (
  { text?: string; delta?: never } | { id: string; delta: string; text?: never }
);
export interface Entry {
  readonly seq: number;
  readonly id: string | undefined;
  readonly agent: string;
  readonly title: string;
  readonly kind: EntryKind;
  readonly state: EntryState;
  readonly text: string;
  readonly image: number | undefined;
  readonly imageKey?: string;
  /** UTF-8 bytes removed from the start of the stream, absent until the first omission. */
  readonly omittedBytes?: number;
  readonly bytes: number;
}
export interface TranscriptOptions {
  maxEntries?: number;
  maxBytes?: number;
  maxEntryBytes?: number;
}
export declare class Transcript {
  constructor(options?: TranscriptOptions);
  /** Last changed entry in update order. at(-1) is the last in insertion order. */
  readonly latest: Entry | undefined;
  readonly length: number;
  readonly bytes: number;
  readonly version: number;
  readonly evicted: number;
  at(index: number): Entry | undefined;
  get(id: string): Entry | undefined;
  indexOf(seq: number): number;
  clear(): void;
  push(record: SessionUpdate): Entry;
  find(query: string, from?: number, direction?: 1 | -1): number;
  selection(start: number, end?: number, maxBytes?: number): string;
}
export interface SessionOptions {
  title?: string;
  theme?: "light" | "dark";
  deck?: Pick<ImageDeck, "draw" | "mode"> & Partial<Pick<ImageDeck, "invalidate">>;
  imageLabel?: (slot: number, key?: string) => string;
  /** Any nonempty message suppresses drawing the image, e.g. while verifying a capture. */
  imageStatus?: (slot: number, key?: string) => string | undefined;
  /** Synchronous callbacks. Defer any asynchronous work to the host. */
  onCopy?: (text: string) => void;
  onSubmit?: (text: string) => void;
}
export interface SessionBounds {
  x?: number;
  y?: number;
  width?: number;
  height?: number;
  subtitle?: string;
  /** Defaults to true. An inactive view keeps its draft without painting a caret. */
  focused?: boolean;
}
export declare class SessionView {
  constructor(transcript?: Transcript, options?: SessionOptions);
  readonly transcript: Transcript;
  readonly following: boolean;
  readonly theme: "light" | "dark";
  readonly editing: "" | "find" | "compose";
  /** Entry and capture at the start of composition. Available inside onSubmit.
   * Undefined without an entry or outside composition. Check current availability
   * before saving a note. The transcript may have changed since the last draw. */
  readonly draftTarget: Readonly<{ seq: number; image: number | undefined; imageKey: string | undefined }> | undefined;
  readonly index: number;
  readonly selected: Entry | undefined;
  readonly query: string;
  /** The selected entry takes precedence over the assigned fallback. */
  image: number | undefined;
  readonly imageKey: string | undefined;
  /** The selection revision and image reference still match the last draw. */
  readonly imageCurrent: boolean;
  /** Set the fallback slot and optional deck ID together. */
  setImage(value: number | undefined, key?: string): void;
  notify(text: string): void;
  select(index: number, extend?: boolean): boolean;
  follow(): void;
  /** Current model selection. Y uses the last successfully drawn selection. */
  selection(): string;
  collapsed(entry: Entry): boolean;
  toggle(): void;
  /** Repeat moves by occurrence, including matches in the same entry. */
  find(query: string, direction?: 1 | -1, repeat?: boolean): boolean;
  /** Mouse coordinates are absolute screen cells. A pane smaller than 34 × 9
   * suspends editing until a usable redraw and never queues a hidden submit. */
  handle(event: InputEvent): boolean;
  /** Stop dragging without changing the selection. */
  cancelPointer(): void;
  /** Bounds are local to the screen or region. */
  draw(ui: Pick<Tidal, "width" | "height" | "text" | "fill" | "measure">, bounds?: SessionBounds): void;
}
