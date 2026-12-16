import type { ImageDeck } from "./attachments.js";

export interface CaptureRef {
  readonly image: number;
  readonly imageKey: string;
}
export interface CaptureInfo extends CaptureRef {
  readonly state: "pending" | "ready" | "expired" | "unavailable";
  /** Expected SHA-256, or the digest of the first accepted PNG. Lowercase hex. */
  readonly sha256?: string | undefined;
  readonly reason?: string | undefined;
}
/** Metadata only. Use a host-owned store for original PNGs, ImageDeck for thumbnails. */
export declare class CaptureStore {
  /** maxEntries bounds metadata independently of ImageDeck. Default 4096, range 1..65536. */
  constructor(deck: Pick<ImageDeck, "digest" | "loadPNG" | "remove">, options?: {maxEntries?: number});
  readonly size: number;
  /** Spread the result into a SessionRecord before loading the PNG. */
  reserve(image: number, options?: {sha256?: string}): CaptureRef;
  info(key: string): CaptureInfo | undefined;
  /** For SessionOptions.imageStatus. Undefined only when the verified thumbnail is ready. */
  status(key: string): string | undefined;
  /** Resolve an outstanding read without publishing pixels. A reason denotes an I/O failure. */
  expire(key: string, reason?: string): boolean;
  /** True on commit. False on cancellation, duplicate, expiry or digest mismatch.
   * Rejects on decoder errors. Reload after eviction requires matching original bytes.
   * transfer opts into handing a standalone, whole ArrayBuffer to ImageDeck.
   * Await sequentially to avoid ImageDeck superseding queued jobs. */
  loadPNG(key: string, bytes: Uint8Array, options?: {transfer?: boolean}): Promise<boolean>;
  remove(key: string): boolean;
  clear(): void;
}
