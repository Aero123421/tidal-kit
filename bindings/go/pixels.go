//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal_pixels.h>

// Pass immutable paint by value to avoid a Go allocation on each sample or draw.
typedef struct { uint32_t rgba[2], ok; } go_gradient_sample;
static go_gradient_sample go_sample_gradient(tidal_gradient paint, float x, float y) {
    go_gradient_sample out = {0};
    out.ok = tidal_pixels_sample_gradient(&paint, x, y, out.rgba);
    return out;
}
static uint32_t go_paint_rect(void *surface, float x, float y, float w, float h,
                              float radius, tidal_gradient paint, uint32_t alpha) {
    return tidal_pixels_paint_rect(surface, x, y, w, h, radius, &paint, alpha);
}

// Keep the metrics output on the C stack for labels measured on every frame.
typedef struct { tidal_text_metrics value; uint32_t ok; } go_metrics_result;
static go_metrics_result go_text_metrics(const void *surface, const char *text,
        uint32_t len, float size, uint32_t bold, float tracking) {
    go_metrics_result out = {0};
    out.ok = tidal_pixels_metrics(surface, text, len, size, bold, tracking, &out.value);
    return out;
}
*/
import "C"

import (
	"errors"
	"math"
	"sync"
	"sync/atomic"
	"unsafe"
)

const (
	MaxPixels     = 8 << 20  // Maximum area of an RGB surface in pixels.
	MaxPNGBytes   = 16 << 20 // Maximum PNG input length for LoadPNG and LoadPNGExact.
	MaxAtlasBytes = 16 << 20 // Maximum packed fallback atlas length.
)

// PixelRect is an absolute rectangle in pixels. Width and Height are nonnegative.
type PixelRect struct{ X, Y, Width, Height float32 }

// GradientKind sets how points in device pixels map to gradient offsets.
type GradientKind uint32

const (
	GradientLinear GradientKind = C.TIDAL_GRADIENT_LINEAR // Projection onto the start-to-end vector.
	GradientRadial GradientKind = C.TIDAL_GRADIENT_RADIAL // Distance from start divided by vector length.
	GradientSweep  GradientKind = C.TIDAL_GRADIENT_SWEEP  // Clockwise turns from the vector, zero at center.
)

// GradientSpread sets how offsets outside [0,1] map into the gradient.
type GradientSpread uint32

const (
	GradientPad     GradientSpread = C.TIDAL_GRADIENT_PAD     // Clamp to the endpoints.
	GradientRepeat  GradientSpread = C.TIDAL_GRADIENT_REPEAT  // Wrap every interval.
	GradientReflect GradientSpread = C.TIDAL_GRADIENT_REFLECT // Alternate direction.
)

// GradientStop gives an RGB24 color and opacity at an offset in [0,1].
type GradientStop struct {
	Offset float32
	Color  Color
	Alpha  uint8
}

// Gradient is an immutable paint for rectangles, path fills and strokes.
// Interpolation uses premultiplied OKLab. Clipping and path transforms
// leave the paint fixed in device pixels. Coordinates, including sample
// points, must have magnitude <= 1,048,576. Use NewGradient to create one.
type Gradient struct{ paint C.tidal_gradient }

// NewGradient copies 2..16 stops in nondecreasing order. The last stop at
// an exact offset wins. The start and end points must be finite and distinct.
func NewGradient(kind GradientKind, spread GradientSpread, x0, y0, x1, y1 float32, stops []GradientStop) (Gradient, error) {
	if len(stops) < 2 || len(stops) > C.TIDAL_GRADIENT_MAX_STOPS {
		return Gradient{}, ErrRange
	}
	if C.tidal_pixels_version() != C.TIDAL_PIXELS_ABI_VERSION {
		return Gradient{}, ErrABI
	}
	g := Gradient{paint: C.tidal_gradient{
		kind: C.uint32_t(kind), spread: C.uint32_t(spread), count: C.uint32_t(len(stops)),
		x0: C.float(x0), y0: C.float(y0), x1: C.float(x1), y1: C.float(y1),
	}}
	for i, stop := range stops {
		g.paint.stops[i] = C.tidal_gradient_stop{
			offset: C.float(stop.Offset), rgb: C.uint32_t(stop.Color), alpha: C.uint32_t(stop.Alpha),
		}
	}
	// Sampling validates the entire paint with the renderer's own rules.
	if _, _, err := g.Sample(x0, y0); err != nil {
		return Gradient{}, err
	}
	return g, nil
}

// Sample returns RGB24 and alpha before coverage and overall opacity.
// Use (x+0.5, y+0.5) for the center of pixel (x, y).
func (g Gradient) Sample(x, y float32) (Color, uint8, error) {
	if g.paint.count == 0 {
		return 0, 0, ErrRange
	}
	out := C.go_sample_gradient(g.paint, C.float(x), C.float(y))
	if out.ok == 0 {
		return 0, 0, ErrRange
	}
	return Color(out.rgba[0]), uint8(out.rgba[1]), nil
}

// PixelSurface owns an RGB24 image. Build with -tags tidal_pixels. Copies
// share one lifetime and mutex. Individual operations are serialized. Keep
// frames and entire Clip callbacks on one goroutine for consistent drawing.
//
// Coordinates start at the top left. Offscreen drawing is allowed. Floating
// point arguments must be finite with magnitude <= 1,048,576. Radii and
// thicknesses are nonnegative. Colors are 0xRRGGBB, alpha is 0..255.
type PixelSurface struct{ state *pixelState }

var nextPixelID atomic.Uint64

type pixelState struct {
	mu    sync.Mutex
	id    uint64 // Immutable lock order for draws involving two surfaces.
	ptr   *C.tidal_pixels_ctx
	w, h  int
	depth int
}

func validPixelSize(w, h int) bool {
	return w > 0 && h > 0 && w <= MaxAxis && h <= MaxAxis && w*h <= MaxPixels
}

// NewPixelSurface creates a black image. Each axis is 1..8192 and total
// area is at most MaxPixels. Defer Close on success.
func NewPixelSurface(width, height int) (*PixelSurface, error) {
	if !validPixelSize(width, height) {
		return nil, ErrSize
	}
	if C.tidal_pixels_version() != C.TIDAL_PIXELS_ABI_VERSION {
		return nil, ErrABI
	}
	ptr := C.tidal_pixels_create(C.uint32_t(width), C.uint32_t(height))
	if ptr == nil {
		return nil, ErrMemory
	}
	return &PixelSurface{state: &pixelState{id: nextPixelID.Add(1), ptr: ptr, w: width, h: height}}, nil
}

func (s *PixelSurface) acquire() (*pixelState, error) {
	if s == nil || s.state == nil {
		return nil, ErrClosed
	}
	st := s.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrClosed
	}
	return st, nil
}

// Close releases all native buffers exactly once, including across copies.
func (s *PixelSurface) Close() error {
	st, err := s.acquire()
	if err == nil {
		C.tidal_pixels_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// Size returns the width and height in pixels, or zeroes after Close.
func (s *PixelSurface) Size() (width, height int) {
	st, err := s.acquire()
	if err != nil {
		return 0, 0
	}
	defer st.mu.Unlock()
	return st.w, st.h
}

// Resize clears to black on size changes. Failure preserves the old image.
// Resize is disallowed inside Clip, even when dimensions match.
func (s *PixelSurface) Resize(width, height int) error {
	if !validPixelSize(width, height) {
		return ErrSize
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if st.depth != 0 {
		return ErrRange
	}
	if C.tidal_pixels_resize(st.ptr, C.uint32_t(width), C.uint32_t(height)) == 0 {
		return ErrMemory
	}
	st.w, st.h = width, height
	return nil
}

// rgb borrows native memory only while st.mu is held.
func (st *pixelState) rgb() []byte {
	return unsafe.Slice((*byte)(unsafe.Pointer(C.tidal_pixels_data(st.ptr))), 3*st.w*st.h)
}

// RGB returns an independent copy of all pixels in row-major R,G,B order.
func (s *PixelSurface) RGB() ([]byte, error) {
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	return append([]byte(nil), st.rgb()...), nil
}

// ColorAt reads one absolute 0xRRGGBB pixel without copying the surface.
// It returns ErrRange outside the image. Drawing clips do not affect reads.
func (s *PixelSurface) ColorAt(x, y int) (Color, error) {
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	if x < 0 || x >= st.w || y < 0 || y >= st.h {
		return 0, ErrRange
	}
	return Color(C.tidal_pixels_color_at(st.ptr, C.uint32_t(x), C.uint32_t(y))), nil
}

// CopyRGB copies all pixels to dst, which must have length 3*width*height.
func (s *PixelSurface) CopyRGB(dst []byte) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if len(dst) != 3*st.w*st.h {
		return ErrRange
	}
	copy(dst, st.rgb())
	return nil
}

// WriteRGB copies exactly 3*width*height bytes into the entire image,
// bypassing the clip. It does not retain src.
func (s *PixelSurface) WriteRGB(src []byte) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if len(src) != 3*st.w*st.h {
		return ErrRange
	}
	copy(st.rgb(), src)
	return nil
}

// Clip intersects the current clip with r for the duration of draw, restoring
// it even on error or panic. Coordinates remain absolute. Up to 32 clips may
// nest. Give draw exclusive use of the surface until it returns.
func (s *PixelSurface) Clip(r PixelRect, draw func() error) (err error) {
	if draw == nil {
		return ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return err
	}
	if C.tidal_pixels_push_clip(st.ptr, C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height)) == 0 {
		st.mu.Unlock()
		return ErrRange
	}
	st.depth++
	st.mu.Unlock()
	defer func() {
		st.mu.Lock()
		defer st.mu.Unlock()
		st.depth--
		if st.ptr == nil {
			if err == nil {
				err = ErrClosed
			}
		} else if C.tidal_pixels_pop_clip(st.ptr) == 0 && err == nil {
			err = ErrRange
		}
	}()
	return draw()
}

func (s *PixelSurface) draw(f func(*C.tidal_pixels_ctx) C.uint32_t) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if f(st.ptr) == 0 {
		return ErrRange
	}
	return nil
}

// Clear fills the current clip with a solid color.
func (s *PixelSurface) Clear(rgb Color) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_clear(p, C.uint32_t(rgb))
	})
}

// Pixel blends a single pixel at signed 32-bit coordinates.
func (s *PixelSurface) Pixel(x, y int, rgb Color, alpha uint8) error {
	if x < math.MinInt32 || x > math.MaxInt32 || y < math.MinInt32 || y > math.MaxInt32 {
		return ErrRange
	}
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_pixel(p, C.int32_t(x), C.int32_t(y), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Rect fills r with optional rounded corners.
func (s *PixelSurface) Rect(r PixelRect, radius float32, rgb Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_rect(p, C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height),
			C.float(radius), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Border strokes the inside of r with optional rounded corners.
func (s *PixelSurface) Border(r PixelRect, radius, thickness float32, rgb Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_border(p, C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height),
			C.float(radius), C.float(thickness), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Gradient fills r with a vertical gradient.
func (s *PixelSurface) Gradient(r PixelRect, radius float32, top, bottom Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_gradient(p, C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height),
			C.float(radius), C.uint32_t(top), C.uint32_t(bottom), C.uint32_t(alpha))
	})
}

// PaintRect fills an optionally rounded rectangle. Alpha multiplies stop opacity.
func (s *PixelSurface) PaintRect(r PixelRect, radius float32, g Gradient, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.go_paint_rect(unsafe.Pointer(p), C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height),
			C.float(radius), g.paint, C.uint32_t(alpha))
	})
}

// Shadow draws a soft shadow around r. Blur is 0..256 pixels.
func (s *PixelSurface) Shadow(r PixelRect, radius, blur float32, rgb Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_shadow(p, C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height),
			C.float(radius), C.float(blur), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Glass blurs the backdrop in r and adds a tint. Blur is 0..256 pixels.
func (s *PixelSurface) Glass(r PixelRect, radius float32, blur int, tint Color, alpha uint8) error {
	if blur < 0 || blur > 256 {
		return ErrRange
	}
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_glass(p, C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height),
			C.float(radius), C.uint32_t(blur), C.uint32_t(tint), C.uint32_t(alpha))
	})
}

// Circle fills a disk centered at (cx, cy).
func (s *PixelSurface) Circle(cx, cy, radius float32, rgb Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_circle(p, C.float(cx), C.float(cy), C.float(radius), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Glow blends a soft radial glow centered at (cx, cy).
func (s *PixelSurface) Glow(cx, cy, radius float32, rgb Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_glow(p, C.float(cx), C.float(cy), C.float(radius), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Line strokes the segment from (x0, y0) to (x1, y1) in pixels.
func (s *PixelSurface) Line(x0, y0, x1, y1, thickness float32, rgb Color, alpha uint8) error {
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_line(p, C.float(x0), C.float(y0), C.float(x1), C.float(y1),
			C.float(thickness), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// Composite scales packed RGB24 (exactly 3*width*height bytes) into r.
// The source is borrowed only during the call.
func (s *PixelSurface) Composite(src []byte, width, height int, r PixelRect, radius float32, alpha uint8) error {
	if !validPixelSize(width, height) || len(src) != 3*width*height {
		return ErrRange
	}
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_composite(p, (*C.uint8_t)(&src[0]), C.uint32_t(len(src)), C.uint32_t(width), C.uint32_t(height),
			C.float(r.X), C.float(r.Y), C.float(r.Width), C.float(r.Height), C.float(radius), C.uint32_t(alpha))
	})
}

// Mask colors a packed coverage bitmap (width*height bytes) at (x, y).
// Useful for host-shaped glyphs or icons. Positions are within ±1,048,576.
func (s *PixelSurface) Mask(src []byte, width, height, x, y int, rgb Color, alpha uint8) error {
	if !validPixelSize(width, height) || len(src) != width*height || x < -1<<20 || x > 1<<20 || y < -1<<20 || y > 1<<20 {
		return ErrRange
	}
	return s.draw(func(p *C.tidal_pixels_ctx) C.uint32_t {
		return C.tidal_pixels_mask(p, (*C.uint8_t)(&src[0]), C.uint32_t(len(src)), C.uint32_t(width), C.uint32_t(height),
			C.int32_t(x), C.int32_t(y), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// PixelFont selects the proportional face. Size is 1..256 pixels
// per em and Tracking adds -64..64 pixels between glyphs.
type PixelFont struct {
	Size     float32
	Bold     bool
	Tracking float32
}

// Measure returns the built-in advance in pixels for up to 4096 UTF-8 bytes.
// Use PixelSurface.Metrics to include a fallback atlas.
func (f PixelFont) Measure(text string) (float32, error) {
	if len(text) > 4096 {
		return 0, ErrRange
	}
	n := C.tidal_pixels_measure((*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)),
		C.float(f.Size), flag(f.Bold), C.float(f.Tracking))
	if n < 0 {
		return 0, ErrRange
	}
	return float32(n), nil
}

// ErrAtlas means the native renderer could not validate or copy an atlas.
var ErrAtlas = errors.New("tidal: could not load fallback atlas (check TKA format and available memory)")

// SetAtlas copies a nonempty .tka fallback atlas of at most MaxAtlasBytes.
// Missing glyphs use masks at the exact pixel size for both weights.
// The atlas survives resizing. Existing pixels stay unchanged until redraw.
// Invalid lengths return ErrRange. ErrAtlas leaves the previous atlas intact.
func (s *PixelSurface) SetAtlas(data []byte) error {
	if len(data) == 0 || len(data) > MaxAtlasBytes {
		return ErrRange
	}
	return s.replaceAtlas(data)
}

// ClearAtlas releases this surface's fallback masks without repainting.
func (s *PixelSurface) ClearAtlas() error {
	return s.replaceAtlas(nil)
}

func (s *PixelSurface) replaceAtlas(data []byte) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_pixels_set_atlas(st.ptr, (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data))), C.uint32_t(len(data))) != 1 {
		return ErrAtlas
	}
	return nil
}

// TextMetrics uses pixels relative to the top left of the em box. Conservative
// ink bounds may start at negative coordinates or overhang Advance. All four
// edges are zero for text without ink. Clipping and opacity have no effect.
type TextMetrics struct {
	Advance                  float32 // Horizontal advance returned by Text.
	Baseline                 float32 // Distance from the top of the em box to the baseline.
	Left, Top, Right, Bottom float32
	Fallback                 uint32 // Glyphs supplied by the surface's atlas.
	Missing                  uint32 // Substitutions for unavailable glyphs.
}

// Metrics measures up to 4096 UTF-8 bytes with the same fallback masks,
// kerning and tracking as Text. It does not draw.
func (s *PixelSurface) Metrics(text string, font PixelFont) (TextMetrics, error) {
	if len(text) > 4096 {
		return TextMetrics{}, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return TextMetrics{}, err
	}
	defer st.mu.Unlock()
	result := C.go_text_metrics(unsafe.Pointer(st.ptr), (*C.char)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), C.float(font.Size), flag(font.Bold), C.float(font.Tracking))
	if result.ok != 1 {
		return TextMetrics{}, ErrRange
	}
	m := result.value
	return TextMetrics{
		Advance: float32(m.advance), Baseline: float32(m.baseline),
		Left: float32(m.left), Top: float32(m.top), Right: float32(m.right), Bottom: float32(m.bottom),
		Fallback: uint32(m.fallback), Missing: uint32(m.missing),
	}, nil
}

// Text draws up to 4096 UTF-8 bytes with the top left of the em box at
// (x, y). It returns the same advance in pixels as PixelSurface.Metrics.
func (s *PixelSurface) Text(x, y float32, text string, f PixelFont, rgb Color, alpha uint8) (float32, error) {
	if len(text) > 4096 {
		return 0, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_pixels_text(st.ptr, C.float(x), C.float(y), (*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)),
		C.float(f.Size), flag(f.Bold), C.float(f.Tracking), C.uint32_t(rgb), C.uint32_t(alpha))
	if n < 0 {
		return 0, ErrRange
	}
	return float32(n), nil
}

// PNGOptions bounds the decoded image. Zero dimensions default independently
// to 1280 by 960. Background is the matte for transparency (default black).
// AllowTall raises the source height limit from 8192 to 32768.
type PNGOptions struct {
	MaxWidth, MaxHeight int
	Background          Color
	AllowTall           bool
}

// PNGError reports the native PNG decoder status. Compare with errors.Is.
type PNGError uint32

const (
	PNGInvalidOptions PNGError = C.TIDAL_PNG_INVALID_OPTIONS
	PNGInvalid        PNGError = C.TIDAL_PNG_INVALID
	PNGUnsupported    PNGError = C.TIDAL_PNG_UNSUPPORTED
	PNGTooLarge       PNGError = C.TIDAL_PNG_TOO_LARGE
	PNGAnimated       PNGError = C.TIDAL_PNG_ANIMATED
	PNGNoMemory       PNGError = C.TIDAL_PNG_NO_MEMORY
)

func (e PNGError) Error() string {
	switch e {
	case PNGInvalidOptions:
		return "tidal: invalid PNG options or active clip"
	case PNGInvalid:
		return "tidal: invalid PNG"
	case PNGUnsupported:
		return "tidal: unsupported PNG format"
	case PNGTooLarge:
		return "tidal: PNG exceeds input limits"
	case PNGAnimated:
		return "tidal: animated PNG"
	case PNGNoMemory:
		return "tidal: PNG allocation failed"
	default:
		return "tidal: unknown PNG error"
	}
}

// LoadPNG replaces the image from a static, non-interlaced 8-bit PNG, fitting
// within the bounds without enlargement. Source limits are MaxPNGBytes, width
// 8192 and 16,777,216 pixels. Errors preserve size and content. Finish all
// Clip callbacks first. The input is borrowed only during this call.
func (s *PixelSurface) LoadPNG(data []byte, opts PNGOptions) error {
	return s.loadPNG(data, opts, false)
}

// LoadPNGExact decodes a PNG at its original size over background. Images
// larger than 8192 on either axis or 8,388,608 pixels return PNGTooLarge.
// An error leaves the surface unchanged.
func (s *PixelSurface) LoadPNGExact(data []byte, background Color) error {
	return s.loadPNG(data, PNGOptions{Background: background}, true)
}

func (s *PixelSurface) loadPNG(data []byte, opts PNGOptions, exact bool) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	flags := flag(opts.AllowTall)
	if exact {
		flags = C.TIDAL_PNG_EXACT
	} else {
		if opts.MaxWidth == 0 {
			opts.MaxWidth = 1280
		}
		if opts.MaxHeight == 0 {
			opts.MaxHeight = 960
		}
		if !validPixelSize(opts.MaxWidth, opts.MaxHeight) {
			return PNGInvalidOptions
		}
	}
	if st.depth != 0 || opts.Background > 0xffffff {
		return PNGInvalidOptions
	}
	if len(data) > MaxPNGBytes {
		return PNGTooLarge
	}
	if len(data) == 0 {
		return PNGInvalid
	}
	status := C.tidal_pixels_load_png_status(st.ptr, (*C.uint8_t)(&data[0]), C.uint32_t(len(data)),
		C.uint32_t(opts.MaxWidth), C.uint32_t(opts.MaxHeight), C.uint32_t(opts.Background), flags)
	if status != C.TIDAL_PNG_OK {
		return PNGError(status)
	}
	st.w, st.h = int(C.tidal_pixels_width(st.ptr)), int(C.tidal_pixels_height(st.ptr))
	return nil
}

// EncodePNG returns an owned copy of the entire image as a lossless,
// non-interlaced RGB8 PNG, independent of the active clip. Large exports
// may exceed the MaxPNGBytes input limit of LoadPNG and LoadPNGExact.
func (s *PixelSurface) EncodePNG() ([]byte, error) {
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	return st.output(C.tidal_pixels_encode_png(st.ptr))
}

// Kitty returns an owned full-image Kitty command for placement at the cursor.
// Use a unique nonzero ID and send only to a known compatible terminal.
func (s *PixelSurface) Kitty(id uint32, cols, rows int) ([]byte, error) {
	if id == 0 || !validPixelSize(cols, rows) {
		return nil, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	return st.output(C.tidal_pixels_kitty(st.ptr, C.uint32_t(id), C.uint32_t(cols), C.uint32_t(rows)))
}

// RemoveKitty returns an owned command to delete the given Kitty image.
func (s *PixelSurface) RemoveKitty(id uint32) ([]byte, error) {
	if id == 0 {
		return nil, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	return st.output(C.tidal_pixels_remove_kitty(st.ptr, C.uint32_t(id)))
}

func (st *pixelState) output(n C.uint32_t) ([]byte, error) {
	if n == 0 || n > math.MaxInt32 {
		return nil, ErrRender
	}
	data := C.tidal_pixels_output(st.ptr)
	if data == nil {
		return nil, ErrRender
	}
	return C.GoBytes(unsafe.Pointer(data), C.int(n)), nil
}

// DrawTo draws the image through Surface.DrawRGB without copying RGB into
// Go memory. It uses cells or an embedded image pane as selected by Run.
func (s *PixelSurface) DrawTo(dst *Surface, area Rect, opts ImageOptions) error {
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	return dst.DrawRGB(area, st.rgb(), st.w, st.h, opts)
}

// DrawToCanvas uses local coordinates and clips the destination before
// fitting, like Canvas.DrawRGB. It avoids copying the RGB data into Go.
func (s *PixelSurface) DrawToCanvas(dst Canvas, area Rect, opts ImageOptions) error {
	return s.DrawTo(&dst.surface, dst.absolute(area), opts)
}

// PixelHintBarLayout pairs local cell placements with the absolute pixel
// area and active clip at draw time. Keep it until the next frame.
type PixelHintBarLayout struct {
	Cells                 HintBarLayout
	Area, Clip            Rect
	CellWidth, CellHeight int
}

// Rect projects a local cell rectangle from Cells to absolute pixels,
// before clipping. For example use l.Rect(l.Cells.Slots[i].Bounds).
func (l PixelHintBarLayout) Rect(local Rect) Rect {
	return Rect{
		X: l.Area.X + local.X*l.CellWidth, Y: l.Area.Y + local.Y*l.CellHeight,
		Width: local.Width * l.CellWidth, Height: local.Height * l.CellHeight,
	}
}

// Hit returns the original item index at an absolute pixel on the surface.
// Pixels outside the clip and disabled or hidden items have no target.
func (l PixelHintBarLayout) Hit(x, y int) (index int, ok bool) {
	c := l.Clip
	if l.CellWidth <= 0 || l.CellHeight <= 0 || x < c.X || y < c.Y || x-c.X >= c.Width || y-c.Y >= c.Height {
		return 0, false
	}
	return l.Cells.Hit((x-l.Area.X)/l.CellWidth, (y-l.Area.Y)/l.CellHeight)
}

// HintBar draws in an absolute integer pixel area with endpoints up to
// MaxAxis. Cell dimensions are 1..MaxAxis pixels. Start with 10 by 24.
// The clip restricts painting and hits while layout uses the full area.
// A nil layout and nil error mean a glyph is missing or text cannot fit.
// In that case draw Surface.HintBar in area.Width/cellWidth columns and
// area.Height/cellHeight rows. Fallback and errors leave pixels unchanged.
func (s *PixelSurface) HintBar(area Rect, cellWidth, cellHeight int, items []Hint, options HintBarOptions) (*PixelHintBarLayout, error) {
	if !area.valid() || area.X > MaxAxis-area.Width || area.Y > MaxAxis-area.Height ||
		cellWidth < 1 || cellWidth > MaxAxis || cellHeight < 1 || cellHeight > MaxAxis {
		return nil, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	result, err := renderHintBar(unsafe.Pointer(st.ptr), nil, area, cellWidth, cellHeight, items, options)
	if err != nil || result.useCells {
		return nil, err
	}
	return &PixelHintBarLayout{
		Cells: result.cells, Area: area, Clip: result.clip,
		CellWidth: cellWidth, CellHeight: cellHeight,
	}, nil
}

// HintBarTarget is a *Surface or Canvas for PresentHintBar.
type HintBarTarget interface {
	HintBar(Rect, []Hint, HintBarOptions) (HintBarLayout, error)
	hintBarTarget(Rect) (*Surface, Rect)
}

func (s *Surface) hintBarTarget(area Rect) (*Surface, Rect) { return s, area }
func (c Canvas) hintBarTarget(area Rect) (*Surface, Rect)   { return &c.surface, c.absolute(area) }

// PresentHintBar draws readable cells on dst and queues a high-resolution
// overlay when the terminal supports it. Coordinates and hits follow dst's
// HintBar method. Call on every draw with a dedicated reusable PixelSurface,
// initially as small as 1x1. A pixel attempt may resize and overwrite it.
// Inside Clip, in monochrome or on a headless surface only cells are drawn.
// Missing glyphs and overlay failures also leave the cell bar in place.
func (s *PixelSurface) PresentHintBar(dst HintBarTarget, area Rect, items []Hint, options HintBarOptions) (HintBarLayout, error) {
	if dst == nil || dst == (*Canvas)(nil) {
		return HintBarLayout{}, ErrClosed
	}
	if !area.valid() {
		return HintBarLayout{}, ErrRange
	}
	target, area := dst.hintBarTarget(area)
	// As in DrawTo, lock pixels before cells. Keep both handles stable
	// until the renderer has copied the overlay and returned the layout.
	pixels, err := s.acquire()
	if err != nil {
		return HintBarLayout{}, err
	}
	defer pixels.mu.Unlock()
	cells, err := target.acquire()
	if err != nil {
		return HintBarLayout{}, err
	}
	defer cells.mu.Unlock()
	area = clipLocal(Rect{Width: cells.w, Height: cells.h}, area)
	var overlay unsafe.Pointer
	if pixels.depth == 0 {
		overlay = unsafe.Pointer(pixels.ptr)
	}
	result, err := renderHintBar(unsafe.Pointer(cells.ptr), overlay, area, 0, 0, items, options)
	if result.pixelWidth != 0 {
		pixels.w, pixels.h = result.pixelWidth, result.pixelHeight
	}
	return result.cells, err
}
