interface Paint { x: number; y: number; fg?: number; bg?: number; attrs?: number }
export type BatchRecord = Paint & (
  | { op: "text"; value: string; maxWidth?: number }
  | { op: "fill"; width: number; height: number; ch?: string }
  | { op: "line"; x1: number; y1: number }
  | { op: "progress"; width: number; value: number }
);
