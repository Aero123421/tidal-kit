//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
#include <stddef.h>

// Only sample data crosses cgo by reference. Keep geometry, events and
// independent brush snapshots on the stack, including during pointer motion.
typedef struct { tidal_trace_plot plot; tidal_brush brush; uint32_t ok; } go_trace;
static go_trace go_trace_draw(void *ctx, tidal_rect area, const float *data, uint32_t count,
        tidal_trace_options opts, tidal_brush brush, uint32_t sync) {
    go_trace r = {0};
    r.brush = brush;
    r.ok = tidal_trace_draw(ctx, &area, data, count, &opts, sync ? &r.brush : NULL, &r.plot);
    return r;
}
static tidal_sample_range go_trace_hit(tidal_trace_plot p, uint32_t x, uint32_t y, uint32_t dots) {
    tidal_sample_range r = {0};
    tidal_trace_hit(&p, x, y, dots, &r);
    return r;
}
static tidal_rect go_trace_band(tidal_trace_plot p, uint32_t first, uint32_t end) {
    tidal_rect r = {0};
    tidal_trace_band(&p, first, end, &r);
    return r;
}
typedef struct { uint32_t xy[2], ok; } go_trace_point;
static go_trace_point go_trace_dot(tidal_trace_plot p, uint32_t i, float v) {
    go_trace_point r = {0};
    r.ok = tidal_trace_dot(&p, i, v, r.xy);
    return r;
}
typedef struct { float value; uint32_t ok; } go_trace_readout;
static go_trace_readout go_trace_value(tidal_trace_plot p, uint32_t y, uint32_t dots) {
    go_trace_readout r = {0};
    r.ok = tidal_trace_value(&p, y, dots, &r.value);
    return r;
}

typedef struct { tidal_brush state; uint32_t status; } go_brush;
static go_brush go_brush_sync(tidal_brush b, tidal_rect area, uint32_t count) {
    go_brush r = {b, 0};
    r.status = tidal_brush_sync(&r.state, &area, count);
    return r;
}
static go_brush go_brush_set(tidal_brush b, uint32_t first, uint32_t end, uint32_t reverse) {
    go_brush r = {b, 0};
    r.status = tidal_brush_set_directional(&r.state, first, end, reverse);
    return r;
}
typedef struct { uint32_t words[6], pixel[4]; } go_brush_input;
static go_brush go_brush_handle(tidal_brush b, go_brush_input e, uint32_t cancel) {
    go_brush r = {b, 0};
    r.status = cancel ? tidal_brush_cancel(&r.state) :
        tidal_brush_event(&r.state, e.words, e.pixel[2] ? e.pixel : NULL);
    return r;
}
*/
import "C"

import (
	"math"
	"unsafe"
)

// MaxTraceSamples is the maximum source length for Trace and Brush.Sync.
const MaxTraceSamples = 1 << 20

// TraceExtent gives finite bounds for the vertical axis. Equal bounds center the line.
type TraceExtent struct{ Min, Max float32 }

// SampleRange is a half-open interval [First, End) in the source slice.
type SampleRange struct{ First, End int }

// TraceOptions defaults to the finite sample extent and a cyan trace on a
// dark background. Selected defaults to the same colors in reverse video.
type TraceOptions struct {
	Extent          *TraceExtent // Clip to an explicit range, Min <= Max.
	Style, Selected *Style
	Highlight       *SampleRange // Validated even with Brush. Styles the whole band, including gaps.
	Brush           *Brush       // Sync to the clipped plot and use its selection instead of Highlight.
}

// TracePlot stores clipped geometry by value. It retains neither samples nor
// the surface. HasExtent is false when autoscaling an empty or all-gap trace.
type TracePlot struct {
	Area      Rect
	Count     int
	Extent    TraceExtent
	HasExtent bool
}

// Trace replaces the clipped area with a chronological Braille trace of up
// to MaxTraceSamples uniformly spaced values. NaN and infinities mark gaps.
// The slice is borrowed only during this call. Redraw after resizing.
func (s *Surface) Trace(area Rect, values []float32, opts TraceOptions) (TracePlot, error) {
	if !area.valid() || len(values) > MaxTraceSamples {
		return TracePlot{}, ErrRange
	}
	style := Style{FG: 0x69e1e5, BG: 0x0b0e18}
	selected := style
	selected.Attrs = Reverse
	if opts.Style != nil {
		style = *opts.Style
	}
	if opts.Selected != nil {
		selected = *opts.Selected
	}
	if !style.valid() || !selected.valid() {
		return TracePlot{}, ErrRange
	}
	o := C.tidal_trace_options{
		fg: C.uint32_t(style.FG), bg: C.uint32_t(style.BG), attrs: C.uint32_t(style.Attrs),
		selected_fg: C.uint32_t(selected.FG), selected_bg: C.uint32_t(selected.BG), selected_attrs: C.uint32_t(selected.Attrs),
	}
	if e := opts.Extent; e != nil {
		o.has_extent, o.min, o.max = 1, C.float(e.Min), C.float(e.Max)
	}
	if r := opts.Highlight; r != nil {
		if !validSampleRange(r.First, r.End) {
			return TracePlot{}, ErrRange
		}
		o.first, o.end = C.uint32_t(r.First), C.uint32_t(r.End)
	}
	var b C.tidal_brush
	if opts.Brush != nil {
		b = opts.Brush.state
	}
	st, err := s.acquire()
	if err != nil {
		return TracePlot{}, err
	}
	defer st.mu.Unlock()
	out := C.go_trace_draw(unsafe.Pointer(st.ptr), area.native(), (*C.float)(unsafe.Pointer(unsafe.SliceData(values))),
		C.uint32_t(len(values)), o, b, flag(opts.Brush != nil))
	if out.ok != 1 {
		return TracePlot{}, ErrRange
	}
	if opts.Brush != nil {
		opts.Brush.state = out.brush
	}
	p := out.plot
	return TracePlot{Area: rectFrom(p.area), Count: int(p.count), Extent: TraceExtent{float32(p.min), float32(p.max)}, HasExtent: p.has_extent != 0}, nil
}

func validSampleRange(first, end int) bool {
	return first >= 0 && first <= end && uint64(end) <= math.MaxUint32
}

func (p TracePlot) native() C.tidal_trace_plot {
	if !p.Area.valid() || p.Count < 0 || p.Count > MaxTraceSamples {
		return C.tidal_trace_plot{}
	}
	return C.tidal_trace_plot{area: p.Area.native(), count: C.uint32_t(p.Count), has_extent: flag(p.HasExtent), min: C.float(p.Extent.Min), max: C.float(p.Extent.Max)}
}

// At returns the half-open source range under an absolute cell, including gaps.
func (p TracePlot) At(x, y int) (first, end int, ok bool) { return p.hit(x, y, false) }

// DotAt refines At to absolute Braille dots (two across and four down per cell).
func (p TracePlot) DotAt(x, y int) (first, end int, ok bool) { return p.hit(x, y, true) }

func (p TracePlot) hit(x, y int, dots bool) (int, int, bool) {
	if !valid(x, y) {
		return 0, 0, false
	}
	r := C.go_trace_hit(p.native(), C.uint32_t(x), C.uint32_t(y), flag(dots))
	return int(r.first), int(r.end), r.first < r.end
}

// Band returns the full cell target of a zero-based sample.
func (p TracePlot) Band(index int) (Rect, bool) { return p.Selection(index, index+1) }

// Selection covers every cell column intersecting [first, end).
func (p TracePlot) Selection(first, end int) (Rect, bool) {
	if !validSampleRange(first, end) {
		return Rect{}, false
	}
	r := rectFrom(C.go_trace_band(p.native(), C.uint32_t(first), C.uint32_t(end)))
	return r, r.Width > 0
}

// Dot projects a finite, in-range sample to absolute Braille dot coordinates.
func (p TracePlot) Dot(index int, value float32) (x, y int, ok bool) {
	if !valid(index) {
		return 0, 0, false
	}
	r := C.go_trace_dot(p.native(), C.uint32_t(index), C.float(value))
	return int(r.xy[0]), int(r.xy[1]), r.ok == 1
}

// ValueAt returns the axis value at the center of an absolute cell row.
func (p TracePlot) ValueAt(y int) (float32, bool) { return p.value(y, false) }

// ValueAtDot returns the axis value at an absolute Braille dot row.
func (p TracePlot) ValueAtDot(y int) (float32, bool) { return p.value(y, true) }

func (p TracePlot) value(y int, dots bool) (float32, bool) {
	if !valid(y) {
		return 0, false
	}
	r := C.go_trace_value(p.native(), C.uint32_t(y), flag(dots))
	return float32(r.value), r.ok == 1
}

// BrushResult describes the effect of a brush event.
type BrushResult uint32

const (
	BrushIgnored   BrushResult = C.TIDAL_BRUSH_IGNORED
	BrushPreview   BrushResult = C.TIDAL_BRUSH_PREVIEW   // Drag started or continued.
	BrushChanged   BrushResult = C.TIDAL_BRUSH_CHANGED   // Selection committed.
	BrushCancelled BrushResult = C.TIDAL_BRUSH_CANCELLED // Previous selection restored.
)

// Brush selects samples on one timeline. Its zero value is ready for Trace.
// Keep it on the app goroutine. Copies are independent and need no cleanup.
// Reset to Brush{} when replacing the source with unrelated samples.
type Brush struct{ state C.tidal_brush }

// Sync publishes geometry for a custom lane or before the first Set.
// Changes to area or count roll back a drag and clamp committed endpoints.
// Trace does this automatically when passed a Brush.
func (b *Brush) Sync(area Rect, count int) error {
	if b == nil || !area.valid() || count < 0 || count > MaxTraceSamples {
		return ErrRange
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return ErrABI
	}
	r := C.go_brush_sync(b.state, area.native(), C.uint32_t(count))
	if r.status != 1 {
		return ErrRange
	}
	b.state = r.state
	return nil
}

// Set replaces the selection with [first, end) clipped to the synced count.
// Use Set(0, 0) to clear.
func (b *Brush) Set(first, end int) error {
	return b.SetDirectional(first, end, false)
}

// SetDirectional is like Set but places the moving cursor on the first
// selected sample when reverse is true. Use it to preserve which end of
// a selection Shift+Arrow extends after rebasing a window of samples.
func (b *Brush) SetDirectional(first, end int, reverse bool) error {
	if b == nil || !validSampleRange(first, end) {
		return ErrRange
	}
	r := C.go_brush_set(b.state, C.uint32_t(first), C.uint32_t(end), flag(reverse))
	if r.status != 1 {
		return ErrRange
	}
	b.state = r.state
	return nil
}

// Range returns the source interval [first, end), including a drag preview.
func (b *Brush) Range() (first, end int, ok bool) {
	if b == nil {
		return 0, 0, false
	}
	return int(b.state.first), int(b.state.end), b.state.first < b.state.end
}

// Cursor returns the moving sample index when a selection exists.
func (b *Brush) Cursor() (int, bool) {
	if b == nil || b.state.first == b.state.end {
		return 0, false
	}
	return int(b.state.cursor), true
}

// Dragging reports whether to keep routing pointer events outside the plot.
func (b *Brush) Dragging() bool { return b != nil && b.state.dragging != 0 }

// Cancel restores the pre-drag selection on lost capture or focus transfer.
// It returns BrushIgnored when no drag is active.
func (b *Brush) Cancel() BrushResult {
	if !b.Dragging() {
		return BrushIgnored
	}
	r := C.go_brush_handle(b.state, C.go_brush_input{}, 1)
	b.state = r.state
	return BrushResult(r.status)
}

// Handle applies one event. Route left presses, captured motion and release
// in absolute cells. Optionally pass one matching MousePixels sample to
// select by dot column. A change of pixel width or Escape cancels the drag.
// Left, Right, Home, End and page keys navigate. Shift extends the selection.
// Redraw for every result except BrushIgnored.
func (b *Brush) Handle(e Event, pixels ...MousePixels) (BrushResult, error) {
	if b == nil {
		return BrushIgnored, ErrRange
	}
	input, err := encodePointerEvent(e, pixels)
	if err != nil {
		return BrushIgnored, err
	}
	r := C.go_brush_handle(b.state, C.go_brush_input{words: input.words, pixel: input.pixel}, 0)
	if r.status > C.TIDAL_BRUSH_CANCELLED {
		return BrushIgnored, ErrRange
	}
	b.state = r.state
	return BrushResult(r.status), nil
}
