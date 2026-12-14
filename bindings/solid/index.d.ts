import type { Accessor } from "solid-js";
import type { AppOptions, Controls, DrawOptions, Focus, Frame, InputEvent, Tidal, Tree } from "tidal-kit";
export {
  batch, createEffect, createMemo, createSignal, onCleanup, onMount, untrack,
} from "solid-js";
export {
  Attr, Viewport, box, button, column, defaultTheme, grid, modal, progress, row, spacer, stack, text, themes, view, virtualList,
} from "tidal-kit";

export type { Painter, Theme, ViewBounds, ViewController } from "tidal-kit";

// The optional recorder is available only when the installed core supports it.
type Recording = Pick<DrawOptions, "recorder" & keyof DrawOptions>;

export interface Clock extends Partial<Pick<Frame, "cellPixels" | "reducedMotion" | "requestFrame">> {
  time: number;
  delta: number;
  focused?: boolean;
}
export interface Session extends Controls {
  /** Borrowed for the owner lifetime. The host owns presentation and destruction. */
  readonly ui: Tidal;
  readonly size: Accessor<Readonly<{ width: number; height: number }>>;
  /** Reading the frame is passive. Request a continuation while drawing. */
  readonly frame: Accessor<Readonly<Clock & Pick<Frame, "focused" | "reducedMotion" | "requestFrame">>>;
  readonly focus: Focus;
  /** Synchronous callback for unhandled input. Returns an early unsubscribe function. */
  onInput(fn: (event: InputEvent) => void): () => void;
}
export type Setup = (session: Session) => () => Tree;
export interface Root {
  /** Pass to browser input bindings. Routes to mounted controls only. */
  readonly focus: Focus;
  /** Repaint the borrowed surface if needed. Call ui.render() separately. */
  draw(frame?: Clock): void;
  dispatch(event: InputEvent): void;
  /** Idempotent. Releases the Solid owner but leaves the surface usable. */
  dispose(): void;
}
export declare function mount(ui: Tidal, setup: Setup, controls?: Partial<Controls> & Recording, initialFrame?: Clock): Root;
export declare function render(setup: Setup, options?: Omit<AppOptions, "onEvent" | "draw"> & Recording): Promise<void>;
