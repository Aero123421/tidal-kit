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
