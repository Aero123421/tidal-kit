//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal_pixels.h>

// Pass matrices by value so drawing and picking reuse the compiled path
// without allocating Go buffers or boxing opaque handles on Go 1.20.
static uint32_t go_fill_path(void *surface, const void *path, tidal_transform m,
                             uint32_t rule, uint32_t rgb, uint32_t alpha) {
    return tidal_pixels_fill_path(surface, path, &m, rule, rgb, alpha);
}
static uint32_t go_stroke_path(void *surface, const void *path, tidal_transform m,
                               float width, uint32_t rgb, uint32_t alpha) {
    return tidal_pixels_stroke_path(surface, path, &m, width, rgb, alpha);
}
static int32_t go_contains(const void *path, tidal_transform m, uint32_t rule, float x, float y) {
    return tidal_pixels_path_contains(path, &m, rule, x, y);
}
static int32_t go_contains_stroke(const void *path, tidal_transform m, float width, float x, float y) {
    return tidal_pixels_path_contains_stroke(path, &m, width, x, y);
}
*/
import "C"

import (
	"errors"
	"math"
	"sync"
	"unsafe"
)

// PathCommand describes one segment of a VectorPath. Begin each contour
// with MoveTo. The zero value moves to (0, 0).
type PathCommand C.tidal_path_command

// MoveTo starts a new contour at (x, y).
func MoveTo(x, y float32) PathCommand {
	return PathCommand{kind: C.TIDAL_PATH_MOVE, x1: C.float(x), y1: C.float(y)}
}

// LineTo adds a straight segment ending at (x, y).
func LineTo(x, y float32) PathCommand {
	return PathCommand{kind: C.TIDAL_PATH_LINE, x1: C.float(x), y1: C.float(y)}
}

// QuadraticTo adds a Bézier curve with one control point.
func QuadraticTo(cx, cy, x, y float32) PathCommand {
	return PathCommand{kind: C.TIDAL_PATH_QUADRATIC, x1: C.float(cx), y1: C.float(cy), x2: C.float(x), y2: C.float(y)}
}

// CubicTo adds a Bézier curve with two control points.
func CubicTo(cx1, cy1, cx2, cy2, x, y float32) PathCommand {
	return PathCommand{kind: C.TIDAL_PATH_CUBIC, x1: C.float(cx1), y1: C.float(cy1),
		x2: C.float(cx2), y2: C.float(cy2), x3: C.float(x), y3: C.float(y)}
}

// ClosePath joins the current contour to its start. Follow with MoveTo
// before adding another segment.
func ClosePath() PathCommand { return PathCommand{kind: C.TIDAL_PATH_CLOSE} }

// Transform maps path coordinates to device pixels. Its zero value is
// the identity. Methods return new transforms in the order called.
type Transform struct {
	matrix C.tidal_transform
	set    bool // Distinguish a deliberate zero matrix from the identity.
}

// Affine maps (x, y) to (a*x + c*y + tx, b*x + d*y + ty).
func Affine(a, b, c, d, tx, ty float32) Transform {
	return Transform{C.tidal_transform{a: C.float(a), b: C.float(b), c: C.float(c), d: C.float(d), tx: C.float(tx), ty: C.float(ty)}, true}
}

func (t Transform) native() C.tidal_transform {
	if !t.set {
		return C.tidal_transform{a: 1, d: 1}
	}
	return t.matrix
}

// Then applies t, followed by next.
func (t Transform) Then(next Transform) Transform {
	m, n := t.native(), next.native()
	return Transform{C.tidal_transform{
		a: n.a*m.a + n.c*m.b, b: n.b*m.a + n.d*m.b,
		c: n.a*m.c + n.c*m.d, d: n.b*m.c + n.d*m.d,
		tx: n.a*m.tx + n.c*m.ty + n.tx, ty: n.b*m.tx + n.d*m.ty + n.ty,
	}, true}
}

// Translate shifts the result by (x, y) pixels.
func (t Transform) Translate(x, y float32) Transform { return t.Then(Affine(1, 0, 0, 1, x, y)) }

// Scale multiplies the result by x and y about the origin.
func (t Transform) Scale(x, y float32) Transform { return t.Then(Affine(x, 0, 0, y, 0, 0)) }

// Rotate turns clockwise about the origin in screen coordinates.
func (t Transform) Rotate(radians float64) Transform {
	s, c := math.Sincos(radians)
	return t.Then(Affine(float32(c), float32(s), float32(-s), float32(c), 0, 0))
}

// FillRule determines the interior of overlapping contours.
type FillRule uint32

const (
	EvenOdd FillRule = C.TIDAL_EVEN_ODD // An odd number of crossings.
	NonZero FillRule = C.TIDAL_NON_ZERO // A nonzero winding number.
)

// ErrPathClosed reports a closed or uninitialized VectorPath.
var ErrPathClosed = errors.New("tidal: closed vector path")

// VectorPath owns flattened contours. Copies share one lock and lifetime.
// Reuse it across frames and surfaces. Defer Close after construction.
type VectorPath struct{ state *pathState }

type pathState struct {
	mu  sync.Mutex
	ptr *C.tidal_pixels_path
}

// NewVectorPath compiles 1..1024 commands without retaining the slice.
// Tolerance is in path units, 0.001..4096. Zero selects 0.2. Use a smaller
// value when enlarging. Invalid commands, more than 1024 flattened vertices
// or a failed native allocation return ErrRange.
func NewVectorPath(commands []PathCommand, tolerance float32) (*VectorPath, error) {
	if len(commands) == 0 || len(commands) > 1024 {
		return nil, ErrRange
	}
	if tolerance == 0 {
		tolerance = 0.2
	}
	if C.tidal_pixels_version() != C.TIDAL_PIXELS_ABI_VERSION {
		return nil, ErrABI
	}
	ptr := C.tidal_pixels_path_create((*C.tidal_path_command)(&commands[0]), C.uint32_t(len(commands)), C.float(tolerance))
	if ptr == nil {
		return nil, ErrRange
	}
	return &VectorPath{state: &pathState{ptr: ptr}}, nil
}

func (p *VectorPath) acquire() (*pathState, error) {
	if p == nil || p.state == nil {
		return nil, ErrPathClosed
	}
	st := p.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrPathClosed
	}
	return st, nil
}

// Close releases the native storage once across copies.
func (p *VectorPath) Close() error {
	st, err := p.acquire()
	if err == nil {
		C.tidal_pixels_path_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// FillPath fills the transformed contours, implicitly closing any open ones.
func (s *PixelSurface) FillPath(path *VectorPath, m Transform, rule FillRule, rgb Color, alpha uint8) error {
	if rgb > 0xffffff || rule > NonZero {
		return ErrRange
	}
	st, err := path.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	return s.draw(func(ctx *C.tidal_pixels_ctx) C.uint32_t {
		return C.go_fill_path(unsafe.Pointer(ctx), unsafe.Pointer(st.ptr), m.native(), C.uint32_t(rule), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

// StrokePath outlines the transformed contours with round caps and joins.
// Width is measured after transformation in device pixels, above 0 up to 16384.
func (s *PixelSurface) StrokePath(path *VectorPath, m Transform, width float32, rgb Color, alpha uint8) error {
	if rgb > 0xffffff {
		return ErrRange
	}
	st, err := path.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	return s.draw(func(ctx *C.tidal_pixels_ctx) C.uint32_t {
		return C.go_stroke_path(unsafe.Pointer(ctx), unsafe.Pointer(st.ptr), m.native(), C.float(width), C.uint32_t(rgb), C.uint32_t(alpha))
	})
}

func pathHit(result C.int32_t) (bool, error) {
	if result < 0 {
		return false, ErrRange
	}
	return result == 1, nil
}

// Contains tests device-space point (x, y) against the fill, independent
// of any surface, clip or opacity.
func (p *VectorPath) Contains(m Transform, rule FillRule, x, y float32) (bool, error) {
	if rule > NonZero {
		return false, ErrRange
	}
	st, err := p.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	return pathHit(C.go_contains(unsafe.Pointer(st.ptr), m.native(), C.uint32_t(rule), C.float(x), C.float(y)))
}

// ContainsStroke tests device-space point (x, y) against the stroke,
// ignoring clips and opacity. Use the same width as StrokePath.
func (p *VectorPath) ContainsStroke(m Transform, width, x, y float32) (bool, error) {
	st, err := p.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	return pathHit(C.go_contains_stroke(unsafe.Pointer(st.ptr), m.native(), C.float(width), C.float(x), C.float(y)))
}
