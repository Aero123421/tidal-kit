export type MarkdownMode = "markdown" | "diff" | "text";
export type MarkdownKind =
  | "text" | "heading" | "list" | "quote" | "strong" | "emphasis" | "code" | "fence" | "link"
  | "added" | "removed" | "hunk" | "file" | "context" | "meta";

export interface MarkdownSpan {
  /** Inert source text, including its formatting delimiters. */
  readonly text: string;
  readonly kind: MarkdownKind;
}

declare const stateBrand: unique symbol;
/** Pass back to formatLine for the next logical line of this message. */
export interface MarkdownState {
  readonly [stateBrand]: true;
  readonly mode: MarkdownMode;
  /** Language of the current fenced block, or an empty string when unspecified. */
  readonly language?: string;
  readonly fence?: "`" | "~";
  readonly size?: number;
}

export interface FormattedLine {
  readonly spans: readonly MarkdownSpan[];
  readonly state: MarkdownState;
  /** Old and new source line numbers within a unified diff hunk. */
  readonly oldLine?: number;
  readonly newLine?: number;
}

/** One logical line, excluding the newline. Use the same mode on successive calls. */
export declare function formatLine(line: string, state?: MarkdownState, mode?: MarkdownMode): FormattedLine;

export interface MarkdownRow extends FormattedLine {
  /** Zero-based absolute index since construction or reset. */
  readonly index: number;
  /** Sanitized source, with an ellipsis if the line exceeded the byte limit. */
  readonly text: string;
  /** Input bytes kept for this line, excluding its line break. */
  readonly bytes: number;
  readonly complete: boolean;
  readonly truncated: boolean;
}

export interface MarkdownStreamOptions {
  mode?: MarkdownMode;
  /** Total rows, including the pending line. Default 1,024. */
  maxLines?: number;
  /** Retained source bytes, excluding line breaks. Default 4 MiB. */
  maxBytes?: number;
  /** Maximum source bytes before discarding the rest of one line. Default min(16 KiB, maxBytes). */
  maxLineBytes?: number;
}

export declare class MarkdownStream {
  constructor(options?: MarkdownStreamOptions);
  readonly mode: MarkdownMode;
  readonly ended: boolean;
  /** Total completed lines, including evicted ones. */
  readonly committed: number;
  readonly droppedLines: number;
  /** Number of completed lines truncated since construction or reset. */
  readonly truncatedLines: number;
  readonly retainedBytes: number;
  /** Number of retained lines including the pending line, if any. */
  readonly length: number;
  readonly pending: MarkdownRow | undefined;
  /** A snapshot of all retained rows. Use at() for a visible window. */
  readonly lines: MarkdownRow[];
  /** Index within the retained window. Negative values count from the end. */
  at(index: number): MarkdownRow | undefined;
  /** Append a text fragment or UTF-8 bytes. Return the number of newly committed lines. */
  push(chunk: string | Uint8Array): number;
  /** Finish a message and flush any incomplete line. Return the number of newly committed lines. */
  end(chunk?: string | Uint8Array): number;
  /** Clear retained lines, counters, parser state and partial input. Keep configured limits. */
  reset(): void;
}

// Keep the state brand private in this ambient module.
export {};
