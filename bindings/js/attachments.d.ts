import type { Tidal, Overlay, AppOptions } from "./index.js";
import type { KittyPlacement, KittyWriter } from "./pixels.js";
export type ImageMode = "auto" | "cells" | "mono" | "kitty" | "sixel";
export interface ImageDeckOptions {
  mode?: ImageMode;
  maxEntries?: number;
  /** Cached RGB thumbnails (default 8 MiB), excludes worker and presenter snapshots. */
  maxBytes?: number;
  maxWidth?: number;
  maxHeight?: number;
  /** Cap per encoded PNG. Maximum and default 16 MiB. */
  maxInputBytes?: number;
  /** Accept source PNG heights up to 32,768 instead of 8,192. Other limits are unchanged. */
  allowTall?: boolean;
  background?: number;
  maxVisible?: number;
  /** Optional Kitty tile compression. SIXEL always uses run-length encoding. */
  compression?: boolean;
  /** Show an immediate draft while runApp refines large cell previews. Default true. */
  progressive?: boolean;
  /** Physical cell dimensions in pixels for opt-in SIXEL mode. Default 8 x 16, each 1..256. */
  cellWidth?: number;
  cellHeight?: number;
}
export interface PNGLoadOptions {
  sha256?: string;
  /** Supersede the running latest-only preview, even across IDs. */
  latest?: boolean;
  /** Consume an entire, dedicated ArrayBuffer. All views detach on submission. */
  transfer?: boolean;
  /** Resolve false on cancellation, preserving any previous thumbnail. */
  signal?: AppOptions["signal"];
}
export interface ImageStats {
  entries: number; cachedBytes: number; pending: number; evictions: number;
  superseded: number; decoded: number;
  /** Verified PNG loads served from a retained thumbnail, including pinned copies across IDs. */
  reused?: number;
  sent: number; bytes: number;
}
export interface ImageFrame { sent: number; deleted: number; bytes: number; compressed: number }
/** Node 20+. Pass as runApp({overlay: deck, ...}) and destroy in finally.
 * With runApp or TestScreen, Kitty attachments share the screen's image
 * panes and respect later drawing. Manual presentation reserves its own
 * rectangles and cannot detect overlapping text or dialogs. */
export declare class ImageDeck implements Overlay {
  private constructor();
  static create(options?: ImageDeckOptions): Promise<ImageDeck>;
  readonly mode: Exclude<ImageMode, "auto">;
  readonly ids: string[];
  readonly stats: ImageStats & { reused: number };
  /** SHA-256 of the PNG registered for this id. Undefined for RGB input and evictions. */
  digest(id: string): string | undefined;
  info(id: string): {width: number; height: number; bytes: number} | undefined;
  /**
   * Await sequentially for every image. New submissions replace the waiting slot.
   * With sha256, the worker verifies the input before reusing a matching thumbnail
   * from any retained ID. Each ID counts separately against maxBytes and maxEntries.
   * Without sha256, reuse is limited to the same ID.
   */
  loadPNG(id: string, bytes: Uint8Array, options?: PNGLoadOptions): Promise<boolean>;
  putRGB(id: string, width: number, height: number, bytes: Uint8Array | Uint8ClampedArray): void;
  remove(id: string): boolean;
  draw(ui: Pick<Tidal, "width" | "height" | "fill" | "text">, id: string, box?: Partial<KittyPlacement>): boolean;
  /** Pass redraw and call prepare(ui) to refine large cell previews in the worker.
   * runApp does this automatically for an ImageDeck overlay. */
  begin(options?: {redraw?: () => void}): void;
  /** Call before ui.render() when managing SIXEL output without runApp. */
  prepare(ui: Tidal): void;
  invalidate(): void;
  present(write: KittyWriter): Promise<ImageFrame>;
  close(write: KittyWriter): Promise<void>;
  destroy(): Promise<void>;
}
