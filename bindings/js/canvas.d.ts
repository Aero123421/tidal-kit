import type { Colors, MouseEvent, Tidal } from "./index.js";

/** Use a dedicated 2D context from a canvas element or an OffscreenCanvas. */
export type CanvasContext =
  | (typeof globalThis extends { CanvasRenderingContext2D: { prototype: infer C } } ? C : never)
  | (typeof globalThis extends { OffscreenCanvasRenderingContext2D: { prototype: infer C } } ? C : never);

export interface CanvasOptions extends Colors {
  /** CSS font-family list, including any desired fallback fonts. */
  fontFamily?: string;
  /** Fraction of the cell height occupied by the font size. Default 0.75, range (0, 1]. */
  fontScale?: number;
}

export type CanvasPoint = Pick<MouseEvent, "x" | "y" | "pixel">;

/** A synchronous presenter for Tidal's incremental frames. The host owns
 * backing dimensions, CSS sizing and input. fg and bg set monochrome colors. */
export declare class CanvasRenderer {
  constructor(context: CanvasContext, options?: CanvasOptions);
  /** Consume a frame and return its byte count, or zero for an unchanged frame.
   * The top rows (default all) fill the entire backing bitmap. */
  present(ui: Tidal, options?: { rows?: number }): number;
  /** Request a full repaint after resetting the bitmap or changing fonts. */
  invalidate(): void;
  /** Map backing pixels to a cell. Includes pixel metadata for integral grids
   * in range. Returns null outside the frame, before paint or after a resize. */
  point(x: number, y: number): CanvasPoint | null;
}
