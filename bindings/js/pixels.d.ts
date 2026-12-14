import type { Bounds, HintBarLayout, HintBarOptions, HintItem, Region, RGBPlacement, Tidal, TraceExtent } from "./index.js";

/** Colors are 0xRRGGBB, opacity is a fraction from 0 to 1. */
export interface Paint { color?: number; opacity?: number }
export interface RoundPaint extends Paint { radius?: number }
export interface StrokePaint extends Paint { thickness?: number }
export type GradientKind = "linear" | "radial" | "sweep";
export type GradientSpread = "pad" | "repeat" | "reflect";
export interface GradientStop {
  offset: number;
  color: number;
  /** 0..1, default 1. Rounded to the nearest byte before interpolation. */
  opacity?: number;
}
export interface GradientOptions {
  /** Default "linear". */
  kind?: GradientKind;
  /** Default "pad". */
  spread?: GradientSpread;
  /** Start or center in absolute surface pixels. */
  from: readonly [number, number];
  /** End, radius point or clockwise sweep's starting ray. */
  to: readonly [number, number];
  /** 2..16 stops in nondecreasing order from 0 to 1. Equal offsets make a hard edge. */
  stops: readonly GradientStop[];
}
/** Immutable paint. Can be shared by different surfaces. */
export declare class Gradient {
  private readonly _brand: never;
  readonly kind: GradientKind;
  readonly spread: GradientSpread;
  readonly from: readonly [number, number];
  readonly to: readonly [number, number];
  readonly stops: readonly Readonly<Required<GradientStop>>[];
  constructor(options: GradientOptions);
}
export type PathPaint = (Paint & { gradient?: never }) |
  { gradient: Gradient; opacity?: number; color?: never };
export interface PixelTraceOptions extends StrokePaint {
  /** Finite min <= max. Equal bounds center the trace. */
  extent: TraceExtent;
  /** Integer origin (default 0, 0) and size (default surface dimensions). */
  x?: number;
  y?: number;
  width?: number;
  height?: number;
  /** Terminal plot width for matching Braille hits, or 0 for standalone drawing. */
  columns?: number;
}
/** Geometry only. Keep the creating PixelSurface open for point queries. */
export declare class PixelTrace {
  private constructor();
  /** Absolute pixel center before clipping. Missing or out-of-range samples return null. */
  point(index: number, value: number): ImagePoint | null;
}
export type PathCommand =
  | readonly ["move" | "line", x: number, y: number]
  | readonly ["quadratic", cx: number, cy: number, x: number, y: number]
  | readonly ["cubic", cx1: number, cy1: number, cx2: number, cy2: number, x: number, y: number]
  /** Elliptical arc. Radians from the right, clockwise positive, at most one turn. */
  | readonly ["arc", cx: number, cy: number, rx: number, ry: number, start: number, sweep: number]
  | readonly ["close"];
export type FillRule = "evenodd" | "nonzero";

/** Immutable affine transform. Maps (x, y) to (a*x + c*y + tx, b*x + d*y + ty).
 * Defaults to identity. Operations apply in call order. */
export declare class Transform {
  private readonly _brand: never;
  readonly a: number;
  readonly b: number;
  readonly c: number;
  readonly d: number;
  readonly tx: number;
  readonly ty: number;
  constructor(a?: number, b?: number, c?: number, d?: number, tx?: number, ty?: number);
  followedBy(next: Transform): Transform;
  translate(x: number, y: number): Transform;
  scale(x: number, y?: number): Transform;
  rotate(radians: number): Transform;
  /** Device position with the same float32 rounding as path vertices. */
  point(x: number, y: number): ImagePoint;
  /** Map a displacement without translation. */
  vector(dx: number, dy: number): ImagePoint;
  /** Throws RangeError for singular or out-of-range inverses, including float32 rank loss. */
  inverse(): Transform;
}

export interface PathFill { transform?: Transform; rule?: FillRule }
export interface PathStroke { transform?: Transform; thickness?: number }
export interface PathBounds {
  readonly minX: number;
  readonly minY: number;
  readonly maxX: number;
  readonly maxY: number;
  /** Inclusive rectangle test in device pixels. */
  contains(x: number, y: number): boolean;
}
export interface PathNearest extends ImagePoint {
  /** Device pixels before rounding the returned point to float32. */
  distance: number;
  /** Position along the segment from 0 to 1. Zero for a collapsed segment. */
  t: number;
  /** Zero-based flattened segment across contours. First wins ties. */
  segment: number;
}
/** Compiled contours owned by one PixelSurface. Hit tests use device pixel
 * coordinates and ignore clips and opacity. */
export declare class VectorPath {
  private constructor();
  private readonly _brand: never;
  contains(x: number, y: number, options?: PathFill): boolean;
  containsStroke(x: number, y: number, options?: PathStroke): boolean;
  /** Flattened device bounds, or null without segments. Thickness defaults
   * to zero. A positive thickness adds half the device width on every side. */
  bounds(options?: PathStroke): PathBounds | null;
  /** Nearest point on the transformed centerline, or null without segments.
   * Includes explicit closing edges. Ignores stroke width, clip and opacity. */
  nearest(x: number, y: number, options?: { transform?: Transform }): PathNearest | null;
  /** Release early. Also released when the surface is destroyed. */
  destroy(): void;
}
export interface FontStyle { size?: number; tracking?: number; bold?: boolean }
/** Measurements in pixels relative to the text origin at the top of the em box.
 * The conservative ink bounds ignore clipping and opacity. All four are zero
 * for a string with no ink. */
export interface TextMetrics {
  /** Horizontal advance, clamped to zero for negative totals. */
  readonly advance: number;
  /** Distance from the origin to the baseline. */
  readonly baseline: number;
  readonly left: number;
  readonly top: number;
  readonly right: number;
  readonly bottom: number;
  /** Number of glyphs supplied by this surface's fallback atlas. */
  readonly fallback: number;
  /** Number of substitutions for unavailable glyphs. */
  readonly missing: number;
}
/** Defaults to half blocks for compatibility. Quadrants require Tidal.drawRGB. */
export interface PixelPlacement extends RGBPlacement {
  /** Legacy alias. True overrides mode with "mono". */
  monochrome?: boolean;
}

export interface ImagePoint { x: number; y: number }
export interface ImageViewOptions {
  /** Integer destination origin, default (0, 0). */
  x?: number;
  y?: number;
  /** Auto averages when shrinking and preserves pixels when magnifying. */
  sampling?: "auto" | "nearest" | "linear";
  /** Fraction from 0 to 1. Defaults to 1. */
  opacity?: number;
}

/** A fitted source image with a movable center. Target coordinates are local
 * display pixels. The center of pixel (x, y) is (x + 0.5, y + 0.5).
 * Keep the creating PixelSurface open. No separate destroy call is needed. */
export declare class ImageViewport {
  private constructor();
  private readonly _brand: never;
  readonly sourceWidth: number;
  readonly sourceHeight: number;
  readonly width: number;
  readonly height: number;
  readonly centerX: number;
  readonly centerY: number;
  /** Magnification relative to fit. */
  readonly zoom: number;
  /** Display pixels per source pixel. */
  readonly scale: number;
  /** Target axes 1..65535. Preserves zoom and clamps the center to the new bounds. */
  resize(width: number, height: number): this;
  reset(): this;
  /** Set the center in source coordinates. */
  moveTo(x: number, y: number): this;
  /** Move the picture by a delta in display pixels. */
  drag(dx: number, dy: number): this;
  /** Set absolute magnification (clamped to 1..8192) around a display point. */
  zoomAt(zoom: number, x: number, y: number): this;
  /** Source to display, without clipping. */
  project(x: number, y: number): ImagePoint;
  /** Display to source, without clipping. */
  unproject(x: number, y: number): ImagePoint;
  /** Source pixel indices, or null outside the viewport or in its margins. */
  pixelAt(x: number, y: number): ImagePoint | null;
}

/** Absolute pixel bounds, defaulting to the remaining surface at (x, y).
 * The right and bottom endpoints must not exceed 8192. */
export interface PixelHintBarOptions extends HintBarOptions, Bounds {
  /** Pixels per column, 1..8192. Default 10. */
  cellWidth?: number;
  /** Pixels per row, 1..8192. Default 24. */
  cellHeight?: number;
}
export interface PixelHintBarLayout {
  readonly cells: HintBarLayout;
  readonly area: Required<Bounds>;
  readonly clip: Required<Bounds>;
  readonly cellWidth: number;
  readonly cellHeight: number;
  /** Convert local cell bounds to absolute pixel bounds before clipping. */
  rect(bounds: Required<Bounds>): Required<Bounds>;
  /** Original item index at an absolute pixel, respecting the active clip and disabled items. */
  hit(x: number, y: number): number | null;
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
  readonly supportsHintBar: boolean;
  /** Returns null without painting if glyphs are missing or too small.
   * Fall back to ui.hintBar with the same number of columns and rows. */
  hintBar(items: readonly HintItem[], options?: PixelHintBarOptions): PixelHintBarLayout | null;
  /** Paint real cells and optionally overlay them on a graphics-capable terminal.
   * Bounds and returned geometry use cells. Use a dedicated surface, as the
   * optional overlay can resize and overwrite it. */
  presentHintBar(ui: Tidal | Region, items: readonly HintItem[], options?: HintBarOptions & Bounds): HintBarLayout;
  clear(color?: number): this;
  pixel(x: number, y: number, color: number, opacity?: number): this;
  /** Read one absolute 0xRRGGBB pixel. Throws RangeError outside the image. */
  colorAt(x: number, y: number): number;
  rect(x: number, y: number, w: number, h: number, style?: RoundPaint): this;
  border(x: number, y: number, w: number, h: number, style?: RoundPaint & StrokePaint): this;
  gradient(x: number, y: number, w: number, h: number,
    style: { top: number; bottom: number; opacity?: number; radius?: number }): this;
  /** Continuous device coordinates, before coverage and global opacity. */
  sampleGradient(gradient: Gradient, x: number, y: number): { color: number; opacity: number };
  /** Sample the gradient at pixel centers (x + 0.5, y + 0.5). */
  paintRect(x: number, y: number, w: number, h: number,
    style: { gradient: Gradient; radius?: number; opacity?: number }): this;
  shadow(x: number, y: number, w: number, h: number, style?: RoundPaint & { blur?: number }): this;
  /** Blur the backdrop, then tint it. Blur is an integer from 0 to 256. */
  glass(x: number, y: number, w: number, h: number,
    style?: { radius?: number; blur?: number; tint?: number; opacity?: number }): this;
  circle(cx: number, cy: number, radius: number, style?: Paint): this;
  glow(cx: number, cy: number, radius: number, style?: Paint): this;
  line(x0: number, y0: number, x1: number, y1: number, style?: StrokePaint): this;
  /** Stroke up to 1,048,576 float32 samples over existing pixels. Nonfinite
   * samples leave gaps. Thickness in (0, 16], default 1.75. Color defaults to 0x69e1e5. */
  trace(values: Float32Array | readonly number[], options: PixelTraceOptions): PixelTrace;
  /** Compile 1..1024 commands. Start with "move" or "arc", including after "close".
   * An arc in an open contour connects to its start with a line.
   * Tolerance in path units defaults to 0.2 (0.001..4096). */
  path(commands: readonly PathCommand[], options?: { tolerance?: number }): VectorPath;
  /** Fills close open contours and default to the evenodd rule. */
  fillPath(path: VectorPath, style?: PathPaint & PathFill): this;
  /** Round caps and joins. Thickness in device pixels, default 1, range (0, 16384]. */
  strokePath(path: VectorPath, style?: PathPaint & PathStroke): this;
  /** Exclusive synchronous callback, coordinates stay absolute. */
  clip(x: number, y: number, w: number, h: number, draw: (surface: this) => void): this;
  /** Copy a nonempty .tka fallback atlas (up to 16 MiB) for this surface.
   * Exact sizes only, both weights. Survives resize. No repaint.
   * A rejected atlas leaves the previous one in use. */
  setAtlas(bytes: Uint8Array): this;
  /** Remove the fallback atlas without repainting. */
  clearAtlas(): this;
  /** Horizontal advance using the current atlas. At most 4096 UTF-8 bytes. */
  measure(value: string, style?: FontStyle): number;
  /** Immutable measurements using the current atlas. At most 4096 UTF-8 bytes. */
  metrics(value: string, style?: FontStyle): TextMetrics;
  /** Top left position. Returns horizontal advance in pixels. */
  text(x: number, y: number, value: string, style?: FontStyle & Paint): number;
  /** An independent RGB24 snapshot. */
  rgb(): Uint8Array;
  /** Reuse caller-owned storage instead of allocating a snapshot. */
  copyRGB<T extends Uint8Array | Uint8ClampedArray>(output: T): T;
  writeRGB(bytes: Uint8Array | Uint8ClampedArray): this;
  /** Independent RGB8 PNG of the whole surface, including pixels outside
   * the active clip. Output can exceed the 16 MiB PNG input limit. */
  encodePNG(): Uint8Array;
  /** Replace from a PNG (up to 16 MiB), fitting within 1280 × 960 by default, preserving aspect
   * ratio without enlargement. Alpha is composited onto the supplied RGB color (default white).
   * Returns this; throws without changing dimensions or pixels on failure. */
  loadPNG(bytes: Uint8Array | Uint8ClampedArray, options?: {
    maxWidth?: number; maxHeight?: number; background?: number;
    /** Raise the source height cap to 32,768 from 8,192. Source width ≤ 8,192,
     * area ≤ 16,777,216 pixels. Output limits are unchanged. */
    allowTall?: boolean;
  }): this;
  /** Load at original size over the supplied RGB color (default white).
   * Limit 8,192 per axis and 8,388,608 pixels. Failures preserve the surface. */
  loadPNGExact(bytes: Uint8Array | Uint8ClampedArray, options?: { background?: number }): this;
  /** Independent surface sharing this Wasm instance for zero-copy draws.
   * Destroy each surface separately, in either order. */
  layer(width: number, height: number): PixelSurface;
  /** Fit the current image in a target of 1..65535 pixels per axis. */
  viewport(width: number, height: number): ImageViewport;
  /** Draw a distinct source matching the viewport's source dimensions.
   * Leaves margins untouched and respects the destination clip. Independently
   * created surfaces require a temporary copy of the source at each draw. */
  drawView(source: PixelSurface, view: ImageViewport, options?: ImageViewOptions): this;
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
