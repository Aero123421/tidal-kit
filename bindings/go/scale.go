//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Keep scalar inputs and results on the stack. Only caller buffers cross
// the boundary by reference, and the library borrows them for one call.
typedef struct { tidal_scale scale; uint32_t ok; } go_scale_result;
static go_scale_result go_scale_init(uint32_t kind, double d0, double d1, double r0, double r1) {
    go_scale_result r = {0};
    r.ok = tidal_scale_init(&r.scale, kind, d0, d1, r0, r1);
    return r;
}
typedef struct { double value; uint32_t ok; } go_scale_value;
static go_scale_value go_scale_one(tidal_scale scale, double value, uint32_t inverse) {
    go_scale_value r = {0};
    r.ok = inverse ? tidal_scale_invert(&scale, value, &r.value)
                   : tidal_scale_project(&scale, value, &r.value);
    return r;
}
static uint32_t go_scale_ticks(tidal_scale scale, double *out, uint32_t capacity) {
    return tidal_scale_ticks(&scale, out, capacity);
}
static uint32_t go_scale_map(tidal_scale scale, const double *src, double *dst,
                             uint32_t count, uint32_t inverse) {
    return tidal_scale_map(&scale, src, dst, count, inverse);
}
static uint32_t go_series_nearest(tidal_scale x, const double *xs, uint32_t count, double position) {
    return tidal_series_nearest(&x, xs, count, position);
}
static uint32_t go_series_points(tidal_scale x, tidal_scale y, const double *xs, const double *ys,
                                 uint32_t count, tidal_series_point *out, uint32_t capacity) {
    return tidal_series_points(&x, &y, xs, ys, count, out, capacity);
}
*/
import "C"

import "unsafe"

// ScaleKind selects the spacing of data values on an axis.
type ScaleKind uint32

const (
	ScaleLinear ScaleKind = C.TIDAL_SCALE_LINEAR
	ScaleLog    ScaleKind = C.TIDAL_SCALE_LOG

	MaxScaleTicks   = 256
	MaxScaleSamples = 1 << 20
)

// Scale maps a bounded data domain to a range of display positions.
// It is immutable and can be copied freely. The zero value is invalid.
type Scale struct{ state C.tidal_scale }

// NewScale builds an axis. Both pairs of endpoints must be finite and
// distinct. Either pair can descend, for example to draw larger values
// higher on a screen. ScaleLog requires positive domain endpoints.
func NewScale(kind ScaleKind, domainStart, domainEnd, rangeStart, rangeEnd float64) (Scale, error) {
	r := C.go_scale_init(C.uint32_t(kind), C.double(domainStart), C.double(domainEnd),
		C.double(rangeStart), C.double(rangeEnd))
	if r.ok == 0 {
		return Scale{}, ErrRange
	}
	return Scale{state: r.scale}, nil
}

// Project returns the display position of a finite value inside the domain,
// including its endpoints. It returns false for an invalid scale or value.
func (s Scale) Project(value float64) (float64, bool) {
	r := C.go_scale_one(s.state, C.double(value), 0)
	return float64(r.value), r.ok != 0
}

// Invert returns the data value at a display position. It returns false
// outside the range, for a nonfinite position or for an invalid scale.
func (s Scale) Invert(position float64) (float64, bool) {
	r := C.go_scale_one(s.state, C.double(position), 1)
	return float64(r.value), r.ok != 0
}

// Ticks returns up to limit tick values in domain order, capped at MaxScaleTicks.
// Linear axes favor 1, 2 and 5 times powers of ten, log axes favor decades.
// A limit of zero yields no ticks and one yields just the domain start.
func (s Scale) Ticks(limit int) ([]float64, error) {
	if limit < 0 {
		return nil, ErrRange
	}
	if limit > MaxScaleTicks {
		limit = MaxScaleTicks
	}
	dst := make([]float64, limit)
	n, err := s.TicksInto(dst)
	if err != nil {
		return nil, err
	}
	return dst[:n], nil
}

func scaleData(buf []float64) *C.double {
	return (*C.double)(unsafe.Pointer(unsafe.SliceData(buf)))
}

// TicksInto writes ticks with len(dst) as the limit and returns the number
// written. The remaining elements of dst are unchanged.
func (s Scale) TicksInto(dst []float64) (int, error) {
	limit := len(dst)
	if limit > MaxScaleTicks {
		limit = MaxScaleTicks
	}
	n := C.go_scale_ticks(s.state, scaleData(dst), C.uint32_t(limit))
	if n > C.uint32_t(limit) {
		return 0, ErrRange
	}
	return int(n), nil
}

// ProjectAll maps up to MaxScaleSamples values in one call. Nonfinite
// or out-of-domain samples produce NaN at their original indices.
func (s Scale) ProjectAll(values []float64) ([]float64, error) {
	return s.mapAll(values, false)
}

// InvertAll maps up to MaxScaleSamples positions in one call. Nonfinite
// or out-of-range positions produce NaN at their original indices.
func (s Scale) InvertAll(positions []float64) ([]float64, error) {
	return s.mapAll(positions, true)
}

func (s Scale) mapAll(src []float64, inverse bool) ([]float64, error) {
	if len(src) > MaxScaleSamples {
		return nil, ErrRange
	}
	dst := make([]float64, len(src))
	if err := s.mapInto(src, dst, inverse); err != nil {
		return nil, err
	}
	return dst, nil
}

// ProjectInto is like ProjectAll but writes to dst[:len(values)]. The source
// and output must start at the same element or be disjoint. A short buffer,
// partial overlap, excess samples or an invalid scale returns ErrRange
// without changing dst.
func (s Scale) ProjectInto(values, dst []float64) error {
	return s.mapInto(values, dst, false)
}

// InvertInto is like InvertAll with the same buffer rules as ProjectInto.
func (s Scale) InvertInto(positions, dst []float64) error {
	return s.mapInto(positions, dst, true)
}

func (s Scale) mapInto(src, dst []float64, inverse bool) error {
	if len(src) > MaxScaleSamples || len(dst) < len(src) ||
		C.go_scale_map(s.state, scaleData(src), scaleData(dst), C.uint32_t(len(src)), flag(inverse)) == 0 {
		return ErrRange
	}
	return nil
}

// Nearest returns the original index closest to position in display space.
// xs must contain at most MaxScaleSamples finite, nondecreasing values.
// Ties favor the lowest index. A position outside the range or a domain
// with no samples returns ok=false. This does not depend on y values.
func (x Scale) Nearest(xs []float64, position float64) (index int, ok bool, err error) {
	if len(xs) > MaxScaleSamples {
		return 0, false, ErrRange
	}
	count := C.uint32_t(len(xs))
	i := C.go_series_nearest(x.state, scaleData(xs), count, C.double(position))
	if i > count {
		return 0, false, ErrRange
	}
	if i == count {
		return 0, false, nil
	}
	return int(i), true, nil
}

// SeriesPoint is a projected sample from the original input at Index.
// Move starts a new stroke. Never connect it to the previous point.
type SeriesPoint struct {
	X, Y  float64
	Index int
	Move  bool
}

// Points reduces an irregular series to visible strokes in input order.
// xs must be finite and nondecreasing. Both slices must have the same
// length, up to MaxScaleSamples. Each rounded x column keeps its first,
// minimum, maximum and last visible samples without duplicates. Nonfinite
// or out-of-domain y values break the line. Short runs within one column
// can disappear. Use Nearest with the original xs to inspect samples.
func (x Scale) Points(y Scale, xs, ys []float64) ([]SeriesPoint, error) {
	var buf SeriesBuffer
	return x.PointsInto(y, xs, ys, &buf)
}

// SeriesBuffer reuses native and Go point storage between frames.
// Its zero value is ready. Use from one goroutine and do not copy after use.
type SeriesBuffer struct {
	raw    []C.tidal_series_point
	points []SeriesPoint
}

// PointsInto is like Points, borrowing the returned slice from buf until
// its next use. Inputs are borrowed only for the duration of this call.
func (x Scale) PointsInto(y Scale, xs, ys []float64, buf *SeriesBuffer) ([]SeriesPoint, error) {
	if buf == nil || len(xs) != len(ys) || len(xs) > MaxScaleSamples {
		return nil, ErrRange
	}
	// Start small even for a million rows. The native pass reports the
	// full count so a dense or wide display needs at most one retry.
	if len(buf.raw) == 0 && len(xs) != 0 {
		size := len(xs)
		if size > 1024 {
			size = 1024
		}
		buf.raw = make([]C.tidal_series_point, size)
	}
	count := C.uint32_t(len(xs))
	project := func() C.uint32_t {
		return C.go_series_points(x.state, y.state, scaleData(xs), scaleData(ys), count,
			unsafe.SliceData(buf.raw), C.uint32_t(len(buf.raw)))
	}
	n := project()
	if n > count {
		return nil, ErrRange
	}
	if int(n) > len(buf.raw) {
		// Leave room for appends and small changes in the viewport.
		size := len(buf.raw) * 2
		if size < int(n) {
			size = int(n)
		}
		if size > MaxScaleSamples {
			size = MaxScaleSamples
		}
		buf.raw = make([]C.tidal_series_point, size)
		if project() != n {
			return nil, ErrABI
		}
	}
	if int(n) > cap(buf.points) {
		buf.points = make([]SeriesPoint, n, len(buf.raw))
	}
	buf.points = buf.points[:n]
	for i, p := range buf.raw[:n] {
		buf.points[i] = SeriesPoint{X: float64(p.x), Y: float64(p.y), Index: int(p.index), Move: p.move != 0}
	}
	return buf.points, nil
}
