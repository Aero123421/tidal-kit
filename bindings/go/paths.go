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
static uint32_t go_fill_gradient(void *surface, const void *path, tidal_transform m,
                                 uint32_t rule, tidal_gradient paint, uint32_t alpha) {
    return tidal_pixels_fill_gradient(surface, path, &m, rule, &paint, alpha);
}
static uint32_t go_stroke_gradient(void *surface, const void *path, tidal_transform m,
                                   float width, tidal_gradient paint, uint32_t alpha) {
    return tidal_pixels_stroke_gradient(surface, path, &m, width, &paint, alpha);
}
static int32_t go_contains(const void *path, tidal_transform m, uint32_t rule, float x, float y) {
    return tidal_pixels_path_contains(path, &m, rule, x, y);
}
static int32_t go_contains_stroke(const void *path, tidal_transform m, float width, float x, float y) {
    return tidal_pixels_path_contains_stroke(path, &m, width, x, y);
}
typedef struct { tidal_transform matrix; uint32_t ok; } go_inverse;
static go_inverse go_transform_inverse(tidal_transform m) {
    go_inverse out = {0};
    out.ok = tidal_pixels_transform_inverse(&m, &out.matrix);
    return out;
}
typedef struct { float xy[2]; uint32_t ok; } go_xy;
static go_xy go_transform_point(tidal_transform m, float x, float y) {
    go_xy out = {0};
    out.ok = tidal_pixels_transform_point(&m, x, y, out.xy);
    return out;
}
static go_xy go_transform_vector(tidal_transform m, float dx, float dy) {
    go_xy out = {0};
    out.ok = tidal_pixels_transform_vector(&m, dx, dy, out.xy);
    return out;
}
typedef struct { tidal_path_bounds bounds; int32_t status; } go_bounds;
static go_bounds go_path_bounds(const void *path, tidal_transform m, float width) {
    go_bounds out = {0};
    out.status = tidal_pixels_path_bounds(path, &m, width, &out.bounds);
    return out;
}
typedef struct { tidal_path_nearest hit; int32_t status; } go_nearest;
static go_nearest go_path_nearest(const void *path, tidal_transform m, float x, float y) {
    go_nearest out = {0};
    out.status = tidal_pixels_path_nearest(path, &m, x, y, &out.hit);
    return out;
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
// with MoveTo or Arc. The zero value moves to (0, 0).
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

// Arc traces an ellipse centered at (cx, cy) with positive radii rx and ry.
// Angles are radians from the right, positive clockwise, with up to one
// turn of signed sweep. A new contour starts at the arc's first point.
// An open contour connects to that point even when sweep is zero.
func Arc(cx, cy, rx, ry, start, sweep float32) PathCommand {
	return PathCommand{kind: C.TIDAL_PATH_ARC, x1: C.float(cx), y1: C.float(cy),
		x2: C.float(rx), y2: C.float(ry), x3: C.float(start), y3: C.float(sweep)}
}

// ClosePath joins the current contour to its start. Follow with MoveTo
// or Arc before adding another segment.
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

// Inverse reverses the mapping. It returns ErrRange for a singular matrix,
// an inverse that becomes singular at float32 precision, or nonfinite or
// out-of-range coefficients. The supported range is ±1,048,576.
func (t Transform) Inverse() (Transform, error) {
	out := C.go_transform_inverse(t.native())
	if out.ok != 1 {
		return Transform{}, ErrRange
	}
	return Transform{matrix: out.matrix, set: true}, nil
}

func transformXY(out C.go_xy) (float32, float32, error) {
	if out.ok != 1 {
		return 0, 0, ErrRange
	}
	return float32(out.xy[0]), float32(out.xy[1]), nil
}

// Point maps a position, including translation. Matrix coefficients,
// inputs and outputs must be finite and within ±1,048,576.
func (t Transform) Point(x, y float32) (float32, float32, error) {
	return transformXY(C.go_transform_point(t.native(), C.float(x), C.float(y)))
}

// Vector maps a displacement, ignoring translation. The same range limits
// apply as for Point. Use this for drag deltas.
func (t Transform) Vector(dx, dy float32) (float32, float32, error) {
	return transformXY(C.go_transform_vector(t.native(), C.float(dx), C.float(dy)))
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

// FillGradient fills contours like FillPath. The transform moves only the path.
func (s *PixelSurface) FillGradient(path *VectorPath, m Transform, rule FillRule, g Gradient, alpha uint8) error {
	if rule > NonZero {
		return ErrRange
	}
	st, err := path.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	return s.draw(func(ctx *C.tidal_pixels_ctx) C.uint32_t {
		return C.go_fill_gradient(unsafe.Pointer(ctx), unsafe.Pointer(st.ptr), m.native(), C.uint32_t(rule), g.paint, C.uint32_t(alpha))
	})
}

// StrokeGradient outlines contours like StrokePath, leaving the gradient fixed.
func (s *PixelSurface) StrokeGradient(path *VectorPath, m Transform, width float32, g Gradient, alpha uint8) error {
	st, err := path.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	return s.draw(func(ctx *C.tidal_pixels_ctx) C.uint32_t {
		return C.go_stroke_gradient(unsafe.Pointer(ctx), unsafe.Pointer(st.ptr), m.native(), C.float(width), g.paint, C.uint32_t(alpha))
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

// PathBounds is an inclusive box in device pixels. A point or a line can
// have zero span. A point inside the box may still miss the path.
type PathBounds struct {
	MinX, MinY, MaxX, MaxY float64
}

// Contains reports whether (x, y) lies inside the box or on its edges.
func (b PathBounds) Contains(x, y float64) bool {
	return b.MinX <= x && x <= b.MaxX && b.MinY <= y && y <= b.MaxY
}

// Bounds encloses the transformed, flattened segments. Use strokeWidth
// zero for the centerline or a positive width up to 16384 device pixels
// for a round stroke. Clips, opacity and isolated moves have no effect.
// A path with no segments returns ok=false and no error.
func (p *VectorPath) Bounds(m Transform, strokeWidth float32) (bounds PathBounds, ok bool, err error) {
	st, err := p.acquire()
	if err != nil {
		return PathBounds{}, false, err
	}
	defer st.mu.Unlock()
	out := C.go_path_bounds(unsafe.Pointer(st.ptr), m.native(), C.float(strokeWidth))
	ok, err = pathHit(out.status)
	b := out.bounds
	return PathBounds{float64(b.min_x), float64(b.min_y), float64(b.max_x), float64(b.max_y)}, ok, err
}

// PathNearest identifies a point on a flattened segment in device pixels.
type PathNearest struct {
	X, Y     float32
	Distance float64 // Euclidean distance before rounding X and Y to float32.
	T        float64 // Fraction along the segment in [0, 1], zero for a collapsed segment.
	Segment  int     // Zero-based across contours, counting explicit closing segments.
}

// Nearest projects (x, y) onto the transformed centerline, ignoring stroke
// width, clips and opacity. The first segment wins ties. Open contours
// stay open. A path with no segments returns ok=false and no error.
func (p *VectorPath) Nearest(m Transform, x, y float32) (hit PathNearest, ok bool, err error) {
	st, err := p.acquire()
	if err != nil {
		return PathNearest{}, false, err
	}
	defer st.mu.Unlock()
	out := C.go_path_nearest(unsafe.Pointer(st.ptr), m.native(), C.float(x), C.float(y))
	ok, err = pathHit(out.status)
	n := out.hit
	return PathNearest{float32(n.x), float32(n.y), float64(n.distance), float64(n.t), int(n.segment)}, ok, err
}
