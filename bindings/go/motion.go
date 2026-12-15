//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Keep the output parameters and transition state on the C stack.
typedef struct { double value; uint32_t ok; } go_easing;
static go_easing go_ease(tidal_bezier curve, double progress) {
    go_easing r = {0};
    r.ok = tidal_ease(&curve, progress, &r.value);
    return r;
}

typedef struct { tidal_transition state; double value; uint32_t status; } go_motion;
static go_motion go_motion_init(double value) {
    go_motion r = {0};
    r.status = tidal_transition_init(&r.state, value);
    return r;
}
static go_motion go_motion_retarget(tidal_transition state, double now, double target,
        double duration, tidal_bezier curve) {
    go_motion r = {state, 0, 0};
    r.status = tidal_transition_retarget(&r.state, now, target, duration, &curve);
    return r;
}
static go_motion go_motion_sample(tidal_transition state, double now, uint32_t reduced) {
    go_motion r = {state, 0, 0};
    r.status = tidal_transition_sample(&r.state, now, reduced, &r.value);
    return r;
}

typedef struct { tidal_frame info; uint32_t ok; } go_frame;
static go_frame go_frame_info(void *ctx) {
    go_frame r = {0};
    r.ok = tidal_frame_info(ctx, &r.info);
    return r;
}
static uint32_t go_request_frame(void *ctx, uint32_t fps) {
    return tidal_request_frame(ctx, fps);
}
*/
import "C"

import (
	"errors"
	"time"
	"unsafe"
)

// Bezier is a cubic timing curve from (0,0) to (1,1). Time runs along
// the x axis. The zero value gives linear timing.
type Bezier struct{ curve C.tidal_bezier }

func bezier(x1, y1, x2, y2 float64) Bezier {
	return Bezier{C.tidal_bezier{x1: C.double(x1), y1: C.double(y1), x2: C.double(x2), y2: C.double(y2)}}
}

// NewBezier accepts x coordinates in [0,1] and y coordinates in
// [-65536,65536]. Values outside [0,1] on the y axis allow overshoot.
func NewBezier(x1, y1, x2, y2 float64) (Bezier, error) {
	b := bezier(x1, y1, x2, y2)
	if _, err := b.At(0); err != nil {
		return Bezier{}, err
	}
	return b, nil
}

// Linear moves at a constant rate.
func Linear() Bezier { return bezier(0, 0, 1, 1) }

// Ease is the default CSS ease curve.
func Ease() Bezier { return bezier(.25, .1, .25, 1) }

// EaseIn starts slowly and accelerates.
func EaseIn() Bezier { return bezier(.42, 0, 1, 1) }

// EaseOut starts quickly and decelerates.
func EaseOut() Bezier { return bezier(0, 0, .58, 1) }

// EaseInOut slows near both endpoints.
func EaseInOut() Bezier { return bezier(.42, 0, .58, 1) }

// At clamps finite progress to [0,1] and returns the curve's y value.
func (b Bezier) At(progress float64) (float64, error) {
	r := C.go_ease(b.curve, C.double(progress))
	if r.ok != 1 {
		return 0, ErrRange
	}
	return float64(r.value), nil
}

// Transition interpolates a number using a caller-supplied monotonic
// clock in seconds. Keep one per animated value on the app goroutine.
// Copies are independent. The zero value starts at zero.
type Transition struct{ state C.tidal_transition }

// NewTransition starts at a constant finite value of magnitude at most 1e100.
func NewTransition(initial float64) (Transition, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return Transition{}, ErrABI
	}
	r := C.go_motion_init(C.double(initial))
	if r.status != 1 {
		return Transition{}, ErrRange
	}
	return Transition{r.state}, nil
}

// Retarget moves from the value at now to target, using Ease unless a
// curve is supplied. Both now and duration are finite nonnegative seconds.
// Target has the same limits as the initial value. A zero duration snaps.
// Repeating the same target, duration and curve keeps the original timeline.
func (t *Transition) Retarget(now, target, duration float64, curve ...Bezier) error {
	if t == nil || len(curve) > 1 {
		return ErrRange
	}
	b := Ease()
	if len(curve) == 1 {
		b = curve[0]
	}
	r := C.go_motion_retarget(t.state, C.double(now), C.double(target), C.double(duration), b.curve)
	if r.status != 1 {
		return ErrRange
	}
	t.state = r.state
	return nil
}

// Sample returns the value at now in seconds and whether to request another
// frame. Optionally pass true for reduced motion to settle at the target
// immediately. A settled transition stays there until retargeted.
func (t *Transition) Sample(now float64, reduced ...bool) (value float64, active bool, err error) {
	if t == nil || len(reduced) > 1 {
		return 0, false, ErrRange
	}
	r := C.go_motion_sample(t.state, C.double(now), flag(len(reduced) == 1 && reduced[0]))
	if r.status > 1 {
		return 0, false, ErrRange
	}
	t.state = r.state
	return float64(r.value), r.status == 1, nil
}

// FrameInfo is fixed for the duration of one App.Draw call.
type FrameInfo struct {
	Seconds       float64 // Monotonic session time, including time without focus.
	Focused       bool
	ReducedMotion bool
}

// FrameInfo returns the current frame's clock and preferences during Draw
// in Run, RunContext or TestScreen. Outside Draw it returns ok=false.
func (s *Surface) FrameInfo() (FrameInfo, bool) {
	st, err := s.acquire()
	if err != nil {
		return FrameInfo{}, false
	}
	defer st.mu.Unlock()
	if st.testFrame != nil {
		return st.testFrame.info, true
	}
	r := C.go_frame_info(unsafe.Pointer(st.ptr))
	return FrameInfo{Seconds: float64(r.info.seconds), Focused: r.info.focused != 0, ReducedMotion: r.info.reduced_motion != 0}, r.ok == 1
}

// ErrNoFrame means RequestFrame was called outside App.Draw.
var ErrNoFrame = errors.New("tidal: request a frame during Draw")

func frameInterval(fps int) time.Duration {
	if fps == 0 {
		return 0
	}
	return (time.Second + time.Duration(fps) - 1) / time.Duration(fps)
}

// RequestFrame schedules one more draw at 1..240 frames per second. The
// fastest request in this draw wins. An earlier redraw replaces it. Call
// again only while animating. Without focus or with reduced motion enabled,
// it returns false and no error. An optional MaxRedrawFPS limit applies
// to this draw too. Ticks and wakes are independent.
func (s *Surface) RequestFrame(fps int) (bool, error) {
	if fps < 1 || fps > 240 {
		return false, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if f := st.testFrame; f != nil {
		if !f.info.Focused || f.info.ReducedMotion {
			return false, nil
		}
		interval := frameInterval(fps)
		if f.remaining == 0 || interval < f.remaining {
			f.remaining = interval
		}
		return true, nil
	}
	switch C.go_request_frame(unsafe.Pointer(st.ptr), C.uint32_t(fps)) {
	case 0:
		return false, nil
	case 1:
		return true, nil
	default:
		return false, ErrNoFrame
	}
}
