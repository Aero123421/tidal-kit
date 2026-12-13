//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal_pixels.h>

// Borrow only the samples. Keep projection records on the C stack.
static uint32_t go_pixels_trace(void *ctx, tidal_pixels_plot p, const float *values,
        float thickness, uint32_t rgb, uint32_t alpha) {
    return tidal_pixels_trace(ctx, &p, values, thickness, rgb, alpha);
}
typedef struct { float xy[2]; uint32_t ok; } go_pixels_trace_point;
static go_pixels_trace_point go_trace_project(tidal_pixels_plot p, uint32_t i, float v) {
    go_pixels_trace_point r = {0};
    r.ok = tidal_pixels_trace_point(&p, i, v, r.xy);
    return r;
}
*/
import "C"

import "unsafe"

// PixelTraceOptions controls how PixelSurface.Trace strokes a signal.
type PixelTraceOptions struct {
	Columns   int     // Terminal plot width for alignment, or zero for a standalone plot.
	Color     Color   // RGB, default black. Use 0x69e1e5 to match Surface.Trace.
	Thickness float32 // Stroke width in pixels, up to 16. Zero selects 1.75.
	Alpha     *uint8  // Nil selects 255. Segments blend separately.
}

// PixelTrace stores a projection by value. It retains neither the samples
// nor the surface. Draw again if the area, count, extent or columns change.
type PixelTrace struct{ plot C.tidal_pixels_plot }

// Trace strokes up to MaxTraceSamples evenly spaced values over existing
// pixels, borrowing values only for this call. NaN and infinities break the
// line. Extent must be finite with Min <= Max. Equal bounds center the line.
//
// Area is a nonempty integer rectangle in absolute pixels, with both axes
// inside [0, MaxAxis). The surface and current clip limit painting without
// changing the projection. For terminal alignment, pass the cell trace's
// column count and provide at least two pixels per column.
func (s *PixelSurface) Trace(area Rect, values []float32, extent TraceExtent, opts PixelTraceOptions) (PixelTrace, error) {
	if !area.valid() || len(values) > MaxTraceSamples || opts.Columns < 0 || opts.Columns > MaxAxis {
		return PixelTrace{}, ErrRange
	}
	plot := C.tidal_pixels_plot{
		x: C.uint32_t(area.X), y: C.uint32_t(area.Y), w: C.uint32_t(area.Width), h: C.uint32_t(area.Height),
		columns: C.uint32_t(opts.Columns), count: C.uint32_t(len(values)), min: C.float(extent.Min), max: C.float(extent.Max),
	}
	if opts.Thickness == 0 {
		opts.Thickness = 1.75
	}
	alpha := uint8(255)
	if opts.Alpha != nil {
		alpha = *opts.Alpha
	}
	err := s.draw(func(ctx *C.tidal_pixels_ctx) C.uint32_t {
		return C.go_pixels_trace(unsafe.Pointer(ctx), plot, (*C.float)(unsafe.Pointer(unsafe.SliceData(values))),
			C.float(opts.Thickness), C.uint32_t(opts.Color), C.uint32_t(alpha))
	})
	if err != nil {
		return PixelTrace{}, err
	}
	return PixelTrace{plot}, nil
}

// Point projects a zero-based index and an in-range value to an absolute
// pixel center before clipping. The top-left pixel has center (0.5, 0.5).
func (p PixelTrace) Point(index int, value float32) (x, y float32, ok bool) {
	if index < 0 || index >= int(p.plot.count) {
		return 0, 0, false
	}
	r := C.go_trace_project(p.plot, C.uint32_t(index), C.float(value))
	return float32(r.xy[0]), float32(r.xy[1]), r.ok == 1
}
