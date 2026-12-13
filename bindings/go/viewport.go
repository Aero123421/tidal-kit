//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal_pixels.h>

// Pass geometry by value so each intermediate result stays on the C stack.
// A zero view is never valid. Return it on error and leave the Go value alone.
static tidal_image_view go_view_init(uint32_t sw, uint32_t sh, uint32_t w, uint32_t h) {
    tidal_image_view v = {0};
    tidal_pixels_view_init(&v, sw, sh, w, h);
    return v;
}
static tidal_image_view go_view_resize(tidal_image_view v, uint32_t w, uint32_t h) {
    return tidal_pixels_view_resize(&v, w, h) ? v : (tidal_image_view){0};
}
static tidal_image_view go_view_reset(tidal_image_view v) {
    return tidal_pixels_view_reset(&v) ? v : (tidal_image_view){0};
}
static tidal_image_view go_view_move_to(tidal_image_view v, double x, double y) {
    return tidal_pixels_view_move_to(&v, x, y) ? v : (tidal_image_view){0};
}
static tidal_image_view go_view_drag(tidal_image_view v, double dx, double dy) {
    return tidal_pixels_view_drag(&v, dx, dy) ? v : (tidal_image_view){0};
}
static tidal_image_view go_view_zoom_at(tidal_image_view v, double zoom, double x, double y) {
    return tidal_pixels_view_zoom_at(&v, zoom, x, y) ? v : (tidal_image_view){0};
}
static double go_view_scale(tidal_image_view v) {
    return tidal_pixels_view_scale(&v);
}

typedef struct { double xy[2]; uint32_t ok; } go_view_point;
static go_view_point go_view_project(tidal_image_view v, double x, double y, uint32_t inverse) {
    go_view_point p = {0};
    p.ok = inverse ? tidal_pixels_view_unproject(&v, x, y, p.xy)
                   : tidal_pixels_view_project(&v, x, y, p.xy);
    return p;
}
typedef struct { uint32_t xy[2], status; } go_view_hit;
static go_view_hit go_view_pixel_at(tidal_image_view v, double x, double y) {
    go_view_hit p = {0};
    p.status = tidal_pixels_view_pixel_at(&v, x, y, p.xy);
    return p;
}
static uint32_t go_draw_view(void *dst, const void *src, tidal_image_view v,
                             int32_t x, int32_t y, uint32_t sampling, uint32_t alpha) {
    return tidal_pixels_draw_view(dst, src, &v, x, y, sampling, alpha);
}
*/
import "C"

import "unsafe"

// Sampling selects the filter used by PixelSurface.DrawView.
type Sampling uint32

const (
	SampleAuto    Sampling = C.TIDAL_SAMPLE_AUTO    // Area average when shrinking, nearest otherwise.
	SampleNearest Sampling = C.TIDAL_SAMPLE_NEAREST // Pick a single source pixel.
	SampleLinear  Sampling = C.TIDAL_SAMPLE_LINEAR  // Bilinear interpolation.
)

// ImageViewport fits a source image into a target rectangle. It owns no
// pixels. Make one with NewImageViewport and copy it for independent views.
// All display coordinates are relative to the target's top left. Pixel (x,y)
// has center (x+0.5,y+0.5). Floating-point inputs must be finite and within
// ±1,048,576. Failed updates leave the view unchanged.
type ImageViewport struct{ view C.tidal_image_view }

// NewImageViewport centers the entire image at zoom 1. Source dimensions
// are 1..8192 and target dimensions are 1..65535, in pixels.
func NewImageViewport(sourceWidth, sourceHeight, width, height int) (ImageViewport, error) {
	if !valid(sourceWidth, sourceHeight, width, height) {
		return ImageViewport{}, ErrSize
	}
	if C.tidal_pixels_version() != C.TIDAL_PIXELS_ABI_VERSION {
		return ImageViewport{}, ErrABI
	}
	v := C.go_view_init(C.uint32_t(sourceWidth), C.uint32_t(sourceHeight), C.uint32_t(width), C.uint32_t(height))
	if v.source_w == 0 {
		return ImageViewport{}, ErrSize
	}
	return ImageViewport{v}, nil
}

// SourceSize returns the required source image dimensions.
func (v ImageViewport) SourceSize() (width, height int) {
	return int(v.view.source_w), int(v.view.source_h)
}

// Size returns the target dimensions, including margins.
func (v ImageViewport) Size() (width, height int) {
	return int(v.view.width), int(v.view.height)
}

// Center returns the point in the source at the center of the target.
func (v ImageViewport) Center() (x, y float64) {
	return float64(v.view.center_x), float64(v.view.center_y)
}

// Zoom returns the magnification relative to the fitted image.
func (v ImageViewport) Zoom() float64 { return float64(v.view.zoom) }

// Scale returns display pixels per source pixel, or zero for an uninitialized view.
func (v ImageViewport) Scale() float64 { return float64(C.go_view_scale(v.view)) }

func (v *ImageViewport) update(next C.tidal_image_view) error {
	if next.source_w == 0 {
		return ErrRange
	}
	v.view = next
	return nil
}

// Resize changes the target dimensions, preserving zoom and center where possible.
func (v *ImageViewport) Resize(width, height int) error {
	if v == nil || v.view.source_w == 0 {
		return ErrRange
	}
	if !valid(width, height) {
		return ErrSize
	}
	next := C.go_view_resize(v.view, C.uint32_t(width), C.uint32_t(height))
	if next.source_w == 0 {
		return ErrSize
	}
	v.view = next
	return nil
}

// Reset recenters the image and returns to zoom 1.
func (v *ImageViewport) Reset() error {
	if v == nil {
		return ErrRange
	}
	return v.update(C.go_view_reset(v.view))
}

// MoveTo centers a source point, clamped to keep the image inside its pan limits.
func (v *ImageViewport) MoveTo(x, y float64) error {
	if v == nil {
		return ErrRange
	}
	return v.update(C.go_view_move_to(v.view, C.double(x), C.double(y)))
}

// Drag moves the displayed picture by a delta in target pixels.
func (v *ImageViewport) Drag(dx, dy float64) error {
	if v == nil {
		return ErrRange
	}
	return v.update(C.go_view_drag(v.view, C.double(dx), C.double(dy)))
}

// ZoomAt sets the fit-relative zoom, clamped to 1..8192. The source point
// under the target position (x,y) stays there where pan limits allow.
func (v *ImageViewport) ZoomAt(zoom, x, y float64) error {
	if v == nil {
		return ErrRange
	}
	return v.update(C.go_view_zoom_at(v.view, C.double(zoom), C.double(x), C.double(y)))
}

// Project maps a source point to the target without clipping.
func (v ImageViewport) Project(x, y float64) (float64, float64, error) {
	return v.project(x, y, false)
}

// Unproject maps a target point to the source without clipping.
func (v ImageViewport) Unproject(x, y float64) (float64, float64, error) {
	return v.project(x, y, true)
}

func (v ImageViewport) project(x, y float64, inverse bool) (float64, float64, error) {
	p := C.go_view_project(v.view, C.double(x), C.double(y), flag(inverse))
	if p.ok == 0 {
		return 0, 0, ErrRange
	}
	return float64(p.xy[0]), float64(p.xy[1]), nil
}

// PixelAt returns the source pixel under a target point. Margins and
// points outside the target return ok=false with no error.
func (v ImageViewport) PixelAt(x, y float64) (sx, sy int, ok bool, err error) {
	p := C.go_view_pixel_at(v.view, C.double(x), C.double(y))
	switch p.status {
	case 0:
		return 0, 0, false, nil
	case 1:
		return int(p.xy[0]), int(p.xy[1]), true, nil
	default:
		return 0, 0, false, ErrRange
	}
}

// DrawView blends a view of src into s at (x,y), honoring s's clip and
// leaving the view's margins unchanged. The source must match SourceSize
// and be distinct from s. No RGB data is copied into Go memory.
func (s *PixelSurface) DrawView(src *PixelSurface, view ImageViewport, x, y int, sampling Sampling, alpha uint8) error {
	if s == nil || s.state == nil || src == nil || src.state == nil {
		return ErrClosed
	}
	if s.state == src.state || sampling > SampleLinear || x < -1<<20 || x > 1<<20 || y < -1<<20 || y > 1<<20 {
		return ErrRange
	}
	// Draws in opposite directions must acquire the same two locks in order.
	first, second := s.state, src.state
	if first.id > second.id {
		first, second = second, first
	}
	first.mu.Lock()
	defer first.mu.Unlock()
	second.mu.Lock()
	defer second.mu.Unlock()
	if first.ptr == nil || second.ptr == nil {
		return ErrClosed
	}
	if C.go_draw_view(unsafe.Pointer(s.state.ptr), unsafe.Pointer(src.state.ptr), view.view,
		C.int32_t(x), C.int32_t(y), C.uint32_t(sampling), C.uint32_t(alpha)) != 1 {
		return ErrRange
	}
	return nil
}
