//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

typedef struct { tidal_layer *ptr; tidal_rect source; } go_layer;
static go_layer go_capture_layer(void *ctx, tidal_rect area) {
    go_layer out = {0};
    out.ptr = tidal_layer_capture(ctx, &area, &out.source);
    return out;
}

// Keep the rectangle on the C stack. Using void pointers avoids boxing
// incomplete C types on Go 1.20 during repeated redraws.
static uint32_t go_draw_layer(void *layer, void *ctx, tidal_rect area,
        uint32_t x, uint32_t y, uint32_t skip_spaces) {
    return tidal_layer_draw(layer, ctx, &area, x, y, skip_spaces);
}
*/
import "C"

import (
	"errors"
	"sync"
	"unsafe"
)

var (
	// ErrLayerCapture means the area contains a pending pixel image or
	// the native allocation failed.
	ErrLayerCapture = errors.New("tidal: cannot capture layer (pending image or allocation failure)")
	// ErrLayerClosed reports use of a closed or uninitialized Layer.
	ErrLayerClosed = errors.New("tidal: closed layer")
)

// Layer is an immutable copy of terminal cells and their styles. It survives
// changes to the original surface, including Resize and Close. Copies share
// one lifetime. Call Close when done, including for empty layers.
type Layer struct{ state *layerState }

type layerState struct {
	mu     sync.RWMutex
	ptr    *C.tidal_layer
	source Rect
}

// CaptureLayer copies the clipped area. An empty area is valid. Pending
// high-resolution image placements cannot be copied and return ErrLayerCapture.
// Rebuild the layer when its content, layout or colors change.
func (s *Surface) CaptureLayer(area Rect) (*Layer, error) {
	if !area.valid() {
		return nil, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	r := C.go_capture_layer(unsafe.Pointer(st.ptr), area.native())
	if r.ptr == nil {
		return nil, ErrLayerCapture
	}
	return &Layer{state: &layerState{ptr: r.ptr, source: rectFrom(r.source)}}, nil
}

// CaptureLayer copies a local rectangle clipped to the canvas.
func (c Canvas) CaptureLayer(area Rect) (*Layer, error) {
	return c.surface.CaptureLayer(c.absolute(area))
}

// Close waits for any active draws and frees the native cells once.
func (l *Layer) Close() error {
	if l == nil || l.state == nil {
		return nil
	}
	st := l.state
	st.mu.Lock()
	defer st.mu.Unlock()
	if st.ptr != nil {
		C.tidal_layer_destroy(st.ptr)
		st.ptr = nil
	}
	return nil
}

func (l *Layer) acquire() (*layerState, error) {
	if l == nil || l.state == nil {
		return nil, ErrLayerClosed
	}
	st := l.state
	st.mu.RLock()
	if st.ptr == nil {
		st.mu.RUnlock()
		return nil, ErrLayerClosed
	}
	return st, nil
}

// Source returns the clipped rectangle in the original surface's absolute
// coordinates, or the zero rectangle after Close.
func (l *Layer) Source() Rect {
	st, err := l.acquire()
	if err != nil {
		return Rect{}
	}
	defer st.mu.RUnlock()
	return st.source
}

// Size returns the captured width and height in cells, or zeroes after Close.
func (l *Layer) Size() (width, height int) {
	r := l.Source()
	return r.Width, r.Height
}

// LayerOptions selects the top left source cell relative to the layer.
// By default DrawLayer starts at (0, 0) and copies spaces too.
type LayerOptions struct {
	SourceX, SourceY int
	// SkipSpaces leaves cells under plain spaces unchanged, even for
	// colored spaces. Spaces with combining marks are still copied.
	SkipSpaces bool
}

// DrawLayer paints a crop at the top left of area without scaling. It skips
// source glyphs cut by the capture, crop or destination edge. Offsets beyond
// the layer draw nothing. The destination keeps its own text cursor.
func (s *Surface) DrawLayer(area Rect, layer *Layer, opts LayerOptions) error {
	if !area.valid() || !valid(opts.SourceX, opts.SourceY) {
		return ErrRange
	}
	ls, err := layer.acquire()
	if err != nil {
		return err
	}
	defer ls.mu.RUnlock()
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.go_draw_layer(unsafe.Pointer(ls.ptr), unsafe.Pointer(st.ptr), area.native(),
		C.uint32_t(opts.SourceX), C.uint32_t(opts.SourceY), flag(opts.SkipSpaces)) != 1 {
		return ErrRange
	}
	return nil
}

// DrawLayer paints into a local destination clipped to the canvas.
func (c Canvas) DrawLayer(area Rect, layer *Layer, opts LayerOptions) error {
	return c.surface.DrawLayer(c.absolute(area), layer, opts)
}
