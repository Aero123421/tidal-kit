import type { ReactElement, ReactNode } from "react";
import type {
  AppOptions, Box as BoxLayout, Container, Controls, DrawOptions, Frame, InputEvent,
  Focus, KeyEvent, Layout, Painter, TextLayout, Tidal, ViewBounds, ViewController, ViewLayout,
} from "tidal-kit";
export { Attr, defaultTheme, themes } from "tidal-kit";
export type { Theme } from "tidal-kit";
export type { InputEvent, KeyEvent, MouseEvent, FocusEvent, PasteEvent, Painter, ViewBounds, ViewController } from "tidal-kit";
// The optional recorder is available only when the installed core supports it.
type Recording = Pick<DrawOptions, "recorder" & keyof DrawOptions>;

export type BoxProps = BoxLayout & { children?: ReactNode };
export type ContainerProps = Container & { children?: ReactNode };
type Inline = string | number | bigint | null | boolean | undefined;
export type TextProps = TextLayout & { gradient?: readonly number[]; children?: Inline | readonly Inline[] };
export type GridProps = Parameters<typeof import("tidal-kit").grid>[0] & { children?: ReactNode };
export type ButtonProps = Parameters<typeof import("tidal-kit").button>[1] & { children?: TextProps["children"] };
export type StackProps = Parameters<typeof import("tidal-kit").stack>[0] & { children?: ReactNode };
export type ModalProps = Parameters<typeof import("tidal-kit").modal>[0] & { children?: ReactNode };
type PassivePainter = ((ui: Tidal, bounds: ViewBounds) => void) | (ViewController & { handle?: never });
type ViewOptions<T> = ViewLayout & (
  | { painter: T; id: string }
  | { painter: T; focusable: false; pointerOnly?: false }
  | { painter: PassivePainter; focusable?: false; pointerOnly?: false }
);
/** Interactive controllers and pointer targets require an id. */
export type ViewProps = ViewOptions<Painter>;
export type ProgressProps = Layout & { value: number };
export type SpinnerProps = TextLayout & {
  variant?: "dots" | "wave" | "ascii";
  active?: boolean;
  /** Milliseconds per glyph. Default 90. */
  interval?: number;
};
export type VirtualListProps = Layout & {
  itemCount: number;
  start?: number;
  rows: number;
  renderItem(index: number): ReactNode;
};
export function Box(props: BoxProps): ReactElement;
export function Column(props: ContainerProps): ReactElement;
export function Row(props: ContainerProps): ReactElement;
export function Grid(props: GridProps): ReactElement;
export function Button(props: ButtonProps): ReactElement;
export function Stack(props: StackProps): ReactElement;
export function Modal(props: ModalProps): ReactElement;
export function Text(props: TextProps): ReactElement;
export function View(props: ViewOptions<ViewController>): ReactElement;
export function View(props: ViewProps): ReactElement;
export function Progress(props: ProgressProps): ReactElement;
export function Spacer(props: { flex?: number }): ReactElement;
export function Spinner(props: SpinnerProps): ReactElement;
export function VirtualList(props: VirtualListProps): ReactElement;
export type RenderOptions = Omit<AppOptions, "draw" | "onEvent"> & Recording;
export interface Time extends Partial<Pick<Frame, "cellPixels" | "reducedMotion" | "requestFrame">> { readonly time: number; readonly delta: number; readonly focused?: boolean }
export interface Size { readonly width: number; readonly height: number }
export interface Session extends Controls {
  /** Borrowed for the component lifetime. The host owns presentation and destruction. */
  readonly ui: Tidal;
  readonly focus: Focus;
}
export function useApp(): Readonly<Session>;
export function useSize(): Size;
/** "manual" observes draws without starting a periodic clock. */
export function useFrame(enabled?: boolean | "manual"): Readonly<Time & Pick<Frame, "focused" | "reducedMotion" | "requestFrame">>;
/** Observe only preference changes, without starting the clock. */
export function useReducedMotion(): boolean;
/** Synchronous callback. Returning a promise is a runtime error. */
export function useInput(callback: (event: InputEvent) => void, enabled?: boolean): void;
/** Synchronous callback. Returning a promise is a runtime error. */
export function useKey(callback: (event: KeyEvent) => void, enabled?: boolean): void;
export interface Root {
  /** Pass to browser input bindings. Routes to mounted controls only. */
  readonly focus: Focus;
  /** Automatic clock subscribers remain. False for manual-only or unmounted roots. */
  readonly clockActive: boolean;
  /** Reconcile and draw. Call ui.render() separately to commit the frame. */
  render(element: ReactNode, frame?: Time): void;
  /** Update time, size and any pending changes, then paint to the current surface. */
  draw(frame?: Time): void;
  dispatch(event: InputEvent): void;
  /** Releases the React tree. Does not destroy the caller's Tidal instance. */
  unmount(): void;
}
export function createRoot(ui: Tidal, controls?: Partial<Controls> & Recording): Root;
/** Node TTY. Auto-animates only when a frame hook is active unless fps is explicit. */
export function render(element: ReactNode, options?: RenderOptions): Promise<void>;
export const App: Readonly<{ render: typeof render }>;
