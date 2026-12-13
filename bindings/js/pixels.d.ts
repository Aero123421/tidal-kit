import type { RGBPlacement, Tidal } from "./index.js";

/** Colors are 0xRRGGBB, opacity is a fraction from 0 to 1. */
export interface Paint { color?: number; opacity?: number }
export interface RoundPaint extends Paint { radius?: number }
export interface StrokePaint extends Paint { thickness?: number }
export interface FontStyle { size?: number; tracking?: number; bold?: boolean }
/** Defaults to half blocks for compatibility. Quadrants require Tidal.drawRGB. */
export interface PixelPlacement extends RGBPlacement {
  /** Legacy alias. True overrides mode with "mono". */
  monochrome?: boolean;
}

export declare class PixelSurface {
  private constructor();
  /** Uses the optional pixel.wasm next to this module. Dimensions in pixels. */
  static create(width: number, height: number,
    wasm?: Parameters<typeof Tidal.create>[2]): Promise<PixelSurface>;
  readonly width: number;
  readonly height: number;
  /** Clears to black if dimensions change. An unsuccessful resize leaves the old surface intact. */
  resize(width: number, height: number): void;
  destroy(): void;
  clear(color?: number): this;
  pixel(x: number, y: number, color: number, opacity?: number): this;
  rect(x: number, y: number, w: number, h: number, style?: RoundPaint): this;
  border(x: number, y: number, w: number, h: number, style?: RoundPaint & StrokePaint): this;
  gradient(x: number, y: number, w: number, h: number,
    style: { top: number; bottom: number; opacity?: number; radius?: number }): this;
  shadow(x: number, y: number, w: number, h: number, style?: RoundPaint & { blur?: number }): this;
  /** Blur the backdrop, then tint it. Blur is an integer from 0 to 256. */
  glass(x: number, y: number, w: number, h: number,
    style?: { radius?: number; blur?: number; tint?: number; opacity?: number }): this;
  circle(cx: number, cy: number, radius: number, style?: Paint): this;
  glow(cx: number, cy: number, radius: number, style?: Paint): this;
  line(x0: number, y0: number, x1: number, y1: number, style?: StrokePaint): this;
  /** Exclusive synchronous callback, coordinates stay absolute. */
  clip(x: number, y: number, w: number, h: number, draw: (surface: this) => void): this;
  measure(value: string, style?: FontStyle): number;
  /** Top left position. Returns horizontal advance in pixels. */
  text(x: number, y: number, value: string, style?: FontStyle & Paint): number;
  /** An independent RGB24 snapshot. */
  rgb(): Uint8Array;
  /** Reuse caller-owned storage instead of allocating a snapshot. */
  copyRGB<T extends Uint8Array | Uint8ClampedArray>(output: T): T;
  writeRGB(bytes: Uint8Array | Uint8ClampedArray): this;
  /** Replace from a PNG (up to 16 MiB), fitting within 1280 × 960 by default, preserving aspect
   * ratio without enlargement. Alpha is composited onto the supplied RGB color (default white).
   * Returns this; throws without changing dimensions or pixels on failure. */
  loadPNG(bytes: Uint8Array | Uint8ClampedArray, options?: {
    maxWidth?: number; maxHeight?: number; background?: number;
    /** Raise the source height cap to 32,768 from 8,192. Source width ≤ 8,192,
     * area ≤ 16,777,216 pixels. Output limits are unchanged. */
    allowTall?: boolean;
  }): this;
  composite(source: PixelSurface, x: number, y: number, w: number, h: number,
    style?: { radius?: number; opacity?: number }): this;
  /** 8-bit coverage bitmap. For example, host-shaped glyphs or an icon alpha channel. */
  mask(bytes: Uint8Array | Uint8ClampedArray, width: number, height: number,
    x: number, y: number, style?: Paint): this;
  blit<T extends { data: Uint8ClampedArray }>(context: {
    createImageData(width: number, height: number): T;
    putImageData(image: T, x: number, y: number): void;
  }, x?: number, y?: number): this;
  /** Full image at the current cursor position, returned as owned Kitty command bytes. */
  kitty(id: number, cols: number, rows: number): Uint8Array;
  removeKitty(id: number): Uint8Array;
  /** Draw in cell coordinates. Does not call render(). */
  drawTo(ui: Pick<Tidal, "width" | "height" | "fill" | "text">, placement?: PixelPlacement): this;
}

export interface KittyPresenterOptions {
  /** Reserve 256 consecutive IDs, starting at 1..0xffffff00. Auto-assigned by default. */
  firstId?: number;
  /** Maximum source pixels to snapshot. Default 8,388,608. */
  maxPixels?: number;
  /** Try node:zlib when it saves bytes. Stream tiles above 1 MiB. Off by default. */
  compression?: boolean;
  /** Wrap changed frames in synchronized updates. Disable when the host does this. */
  synchronized?: boolean;
}

export interface KittyPlacement {
  /** Zero-based column and row in the terminal. Both default to 0. */
  x?: number;
  y?: number;
  cols: number;
  rows: number;
}

export interface KittyStats {
  /** Number of tiles in this placement, including unchanged tiles. */
  readonly tiles: number;
  /** Tiles actually transmitted, including compressed tiles. */
  readonly sent: number;
  /** Images retired due to a move, resize, recovery or close. */
  readonly deleted: number;
  readonly compressed: number;
  /** All bytes written, including control sequences. */
  readonly bytes: number;
}

/** Resolve only after accepting the entire chunk and draining any backpressure. */
export type KittyWriter = (chunk: Uint8Array) => void | Promise<void>;

/** Stateful, exclusive ownership of one Kitty Graphics image region. */
export declare class KittyPresenter {
  constructor(options?: KittyPresenterOptions);
  /** Captures RGB synchronously. Await completion before presenting another frame. */
  present(surface: PixelSurface, placement: KittyPlacement, write: KittyWriter): Promise<KittyStats>;
  /** Present tightly packed RGB24 without a PixelSurface. Synchronously snapshots changed frames. */
  presentRGB(width: number, height: number, bytes: Uint8Array | Uint8ClampedArray,
    placement: KittyPlacement, write: KittyWriter): Promise<KittyStats>;
  /** Resynchronize after a screen clear or a failure flushing a host buffer. */
  invalidate(): void;
  /** Delete owned terminal images and free the snapshot. Retry on write failure. */
  close(write: KittyWriter): Promise<KittyStats>;
}
