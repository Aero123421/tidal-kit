//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
#include <stddef.h>

// Events and state cross cgo by value. Native calls borrow C stack buffers.
typedef struct { uint32_t words[6], pixel[4]; } go_pointer_input;
typedef struct { double xy[2]; uint32_t ok; } go_pane_point;
static go_pane_point go_pane_project(tidal_pane_map m, double x, double y) {
    go_pane_point r = {0};
    r.ok = tidal_pane_project(&m, x, y, r.xy);
    return r;
}
static go_pane_point go_pane_unproject(tidal_pane_map m, double x, double y, uint32_t mode) {
    go_pane_point r = {0};
    r.ok = tidal_pane_unproject(&m, x, y, mode, r.xy);
    return r;
}
static go_pane_point go_pane_pointer(tidal_pane_map m, go_pointer_input e, uint32_t mode) {
    go_pane_point r = {0};
    r.ok = tidal_pane_pointer(&m, e.words, e.pixel[2] ? e.pixel : NULL, mode, r.xy);
    return r;
}

typedef struct { tidal_gesture state; uint32_t status; } go_gesture;
static tidal_gesture go_gesture_init(uint32_t repeat_ms, uint16_t slop_px) {
    tidal_gesture state = {0};
    // The slop type enforces the full native input range.
    tidal_gesture_init(&state, repeat_ms, slop_px);
    return state;
}
static go_gesture go_gesture_sync(tidal_gesture s, tidal_rect area) {
    go_gesture r = {s, 0};
    r.status = tidal_gesture_sync(&r.state, &area);
    return r;
}
static go_gesture go_gesture_event(tidal_gesture s, go_pointer_input e, uint64_t now_ms) {
    go_gesture r = {s, 0};
    r.status = tidal_gesture_event(&r.state, e.words, e.pixel[2] ? e.pixel : NULL, now_ms);
    return r;
}
static go_gesture go_gesture_cancel(tidal_gesture s) {
    go_gesture r = {s, 0};
    r.status = tidal_gesture_cancel(&r.state);
    return r;
}

typedef struct { tidal_slider state; uint32_t status; } go_slider;
static go_slider go_slider_init(uint32_t maximum, uint32_t value, uint32_t page) {
    go_slider r = {0};
    r.status = tidal_slider_init(&r.state, maximum, value, page);
    return r;
}
static go_slider go_slider_set(tidal_slider s, uint32_t value) {
    go_slider r = {s, 0};
    r.status = tidal_slider_set(&r.state, value);
    return r;
}
static go_slider go_slider_sync(tidal_slider s, tidal_rect area, uint32_t axis) {
    go_slider r = {s, 0};
    r.status = tidal_slider_sync(&r.state, &area, axis);
    return r;
}
static go_slider go_slider_draw(tidal_slider s, void *ctx, tidal_rect area,
        uint32_t axis, uint32_t focused, tidal_theme theme) {
    go_slider r = {s, 0};
    r.status = tidal_slider_draw(&r.state, ctx, &area, axis, focused, &theme);
    return r;
}
static go_slider go_slider_event(tidal_slider s, go_pointer_input e) {
    go_slider r = {s, 0};
    r.status = tidal_slider_event(&r.state, e.words, e.pixel[2] ? e.pixel : NULL);
    return r;
}
static go_slider go_slider_cancel(tidal_slider s) {
    go_slider r = {s, 0};
    r.status = tidal_slider_cancel(&r.state);
    return r;
}
*/
import "C"

import "unsafe"

// MapMode controls coordinates beyond a PaneMap's edges.
type MapMode uint32

const (
	MapFree   MapMode = C.TIDAL_MAP_FREE   // Extend past the pane.
	MapInside MapMode = C.TIDAL_MAP_INSIDE // Reject points outside the half-open pane.
	MapClamp  MapMode = C.TIDAL_MAP_CLAMP  // Keep captured drags just inside the raster.
)

// PaneMap relates absolute terminal cells to local pixels in a stretched
// raster. Use the final visible Area and the actual raster Width and Height
// (1..65535), including any padding. Both coordinate systems have centers
// at n+0.5. Invalid geometry or inputs return ok=false. The area must be
// nonempty and end within MaxAxis. Coordinates must be finite within ±2^40.
type PaneMap struct {
	Area          Rect
	Width, Height int
}

func (m PaneMap) native() C.tidal_pane_map {
	if !m.Area.valid() || !valid(m.Width, m.Height) {
		return C.tidal_pane_map{}
	}
	return C.tidal_pane_map{area: m.Area.native(), width: C.uint32_t(m.Width), height: C.uint32_t(m.Height)}
}

// Project converts a local raster point to fractional cells without clipping.
func (m PaneMap) Project(x, y float64) (cx, cy float64, ok bool) {
	r := C.go_pane_project(m.native(), C.double(x), C.double(y))
	return float64(r.xy[0]), float64(r.xy[1]), r.ok == 1
}

// Unproject converts fractional cells to a raster point. Supply at most
// one mode. The default is MapFree.
func (m PaneMap) Unproject(x, y float64, mode ...MapMode) (rx, ry float64, ok bool) {
	fit := MapFree
	if len(mode) > 1 {
		return 0, 0, false
	}
	if len(mode) == 1 {
		fit = mode[0]
	}
	r := C.go_pane_unproject(m.native(), C.double(x), C.double(y), C.uint32_t(fit))
	return float64(r.xy[0]), float64(r.xy[1]), r.ok == 1
}

// Pointer returns the raster point under an in-pane mouse event. Pass
// one matching MousePixels sample when available, otherwise the center
// of the event's cell is used.
func (m PaneMap) Pointer(e Event, pixels ...MousePixels) (x, y float64, ok bool) {
	return m.PointerMode(e, MapInside, pixels...)
}

// PointerMode is Pointer with explicit edge handling, e.g. MapClamp during a drag.
func (m PaneMap) PointerMode(e Event, mode MapMode, pixels ...MousePixels) (x, y float64, ok bool) {
	input, err := encodePointerEvent(e, pixels)
	if err != nil {
		return 0, 0, false
	}
	r := C.go_pane_pointer(m.native(), input, C.uint32_t(mode))
	return float64(r.xy[0]), float64(r.xy[1]), r.ok == 1
}

func encodePointerEvent(e Event, pixels []MousePixels) (C.go_pointer_input, error) {
	if len(pixels) > 1 {
		return C.go_pointer_input{}, ErrRange
	}
	raw, err := encodeEvent(e)
	if err != nil {
		return C.go_pointer_input{}, err
	}
	input := C.go_pointer_input{words: raw}
	if len(pixels) == 1 && pixels[0] != (MousePixels{}) {
		p := pixels[0]
		if !p.matches(e) {
			return C.go_pointer_input{}, ErrRange
		}
		input.pixel = [4]C.uint32_t{C.uint32_t(p.X), C.uint32_t(p.Y), C.uint32_t(p.CellWidth), C.uint32_t(p.CellHeight)}
	}
	return input, nil
}

// GestureResult describes the effect of one event or layout change.
type GestureResult uint32

const (
	GestureIgnored   GestureResult = C.TIDAL_GESTURE_IGNORED
	GesturePressed   GestureResult = C.TIDAL_GESTURE_PRESSED   // Save the original position if needed.
	GestureDragged   GestureResult = C.TIDAL_GESTURE_DRAGGED   // Drag started or continued.
	GestureClicked   GestureResult = C.TIDAL_GESTURE_CLICKED   // Clicks is now 1, 2 or 3.
	GestureReleased  GestureResult = C.TIDAL_GESTURE_RELEASED  // Drag ended, possibly without a move event.
	GestureCancelled GestureResult = C.TIDAL_GESTURE_CANCELLED // Discard the active gesture.
)

// Gesture recognizes primary-button clicks and drags for one target. Its
// zero value uses a 400 ms repeat window and 3 pixels of tolerance. Call
// Sync with the painted area before routing events. Copies are independent.
// Keep the gesture on the UI goroutine. No timer or cleanup is needed.
type Gesture struct {
	state       C.tidal_gesture
	initialized bool
}

// NewGesture sets the maximum delay from release to the next press and
// the permitted pixel movement per axis within one cell. Set repeatMS to
// zero to disable grouped clicks or slopPX to zero for exact pixel matches.
func NewGesture(repeatMS uint32, slopPX uint16) Gesture {
	return Gesture{state: C.go_gesture_init(C.uint32_t(repeatMS), C.uint16_t(slopPX)), initialized: true}
}

func (g *Gesture) native() C.tidal_gesture {
	if !g.initialized {
		return C.go_gesture_init(400, 3)
	}
	return g.state
}

// Held reports whether to keep routing moves and releases outside the target.
func (g *Gesture) Held() bool { return g != nil && g.state.held != 0 }

// Dragging stays true after crossing the movement threshold until release or cancellation.
func (g *Gesture) Dragging() bool { return g != nil && g.state.dragging != 0 }

// Clicks returns the prospective or completed click count. It cycles from
// one to three, and is zero during a drag or after cancellation.
func (g *Gesture) Clicks() int {
	if g == nil {
		return 0
	}
	return int(g.state.clicks)
}

func (g *Gesture) apply(r C.go_gesture) (GestureResult, error) {
	if r.status > C.TIDAL_GESTURE_CANCELLED {
		return GestureIgnored, ErrRange
	}
	g.state, g.initialized = r.state, true
	return GestureResult(r.status), nil
}

// Sync sets the target's absolute, clipped cell rectangle. A change cancels
// any hold and clears the click count. An empty rectangle disables the target.
func (g *Gesture) Sync(area Rect) (GestureResult, error) {
	if g == nil || !area.valid() {
		return GestureIgnored, ErrRange
	}
	return g.apply(C.go_gesture_sync(g.native(), area.native()))
}

// Handle takes an absolute event, its monotonic timestamp in milliseconds
// and at most one matching pixel sample. Forward the final position on both
// GestureClicked and GestureReleased. A key, blur or paste start can cancel
// a hold. Continue routing the original event to its intended handler.
func (g *Gesture) Handle(e Event, nowMS uint64, pixels ...MousePixels) (GestureResult, error) {
	if g == nil {
		return GestureIgnored, ErrRange
	}
	input, err := encodePointerEvent(e, pixels)
	if err != nil {
		return GestureIgnored, err
	}
	return g.apply(C.go_gesture_event(g.native(), input, C.uint64_t(nowMS)))
}

// Cancel clears the click sequence and returns GestureCancelled if held.
// Call it when a target changes meaning without changing its rectangle.
func (g *Gesture) Cancel() GestureResult {
	if g == nil || !g.initialized {
		return GestureIgnored
	}
	result, _ := g.apply(C.go_gesture_cancel(g.state))
	return result
}

// SliderResult reports when to redraw or commit a slider value.
type SliderResult uint32

const (
	SliderIgnored   SliderResult = C.TIDAL_SLIDER_IGNORED
	SliderPreview   SliderResult = C.TIDAL_SLIDER_PREVIEW   // Tentative drag value.
	SliderChanged   SliderResult = C.TIDAL_SLIDER_CHANGED   // Committed value.
	SliderCancelled SliderResult = C.TIDAL_SLIDER_CANCELLED // Pre-drag value restored.
)

// Slider is an integer control. Initialize it with NewSlider and keep it
// on the app goroutine. Copies are independent and need no cleanup.
type Slider struct{ state C.tidal_slider }

// NewSlider sets a maximum of 1..2147483647 and a value in [0,maximum].
// The optional page step is 1..maximum. Zero or omitted defaults to
// one tenth of maximum rounded up.
func NewSlider(maximum, value int, page ...int) (Slider, error) {
	step := 0
	if len(page) > 1 {
		return Slider{}, ErrRange
	}
	if len(page) == 1 {
		step = page[0]
	}
	if !valid(maximum, value, step) {
		return Slider{}, ErrRange
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return Slider{}, ErrABI
	}
	r := C.go_slider_init(C.uint32_t(maximum), C.uint32_t(value), C.uint32_t(step))
	if r.status != 1 {
		return Slider{}, ErrRange
	}
	return Slider{r.state}, nil
}

// Maximum is the inclusive upper limit.
func (s Slider) Maximum() int { return int(s.state.maximum) }

// Page is the step for PageUp, PageDown and Shift+arrow.
func (s Slider) Page() int { return int(s.state.page) }

// Value includes the current drag preview.
func (s Slider) Value() int { return int(s.state.value) }

// Fraction is Value divided by Maximum, or zero before initialization.
func (s Slider) Fraction() float64 {
	if s.state.maximum == 0 {
		return 0
	}
	return float64(s.state.value) / float64(s.state.maximum)
}

// Dragging reports whether to keep routing pointer input outside the track.
func (s *Slider) Dragging() bool { return s != nil && s.state.dragging != 0 }

// Set replaces the value and abandons any drag.
func (s *Slider) Set(value int) error {
	if s == nil || !valid(value) {
		return ErrRange
	}
	r := C.go_slider_set(s.state, C.uint32_t(value))
	if r.status != 1 {
		return ErrRange
	}
	s.state = r.state
	return nil
}

func (s *Slider) apply(r C.go_slider) (SliderResult, error) {
	if r.status > C.TIDAL_SLIDER_CANCELLED {
		return SliderIgnored, ErrRange
	}
	s.state = r.state
	return SliderResult(r.status), nil
}

// Sync publishes a visible track for custom drawing. Values increase
// rightward with SplitColumns and upward with SplitRows. Empty geometry
// disables pointer input. Changing geometry cancels an active drag.
func (s *Slider) Sync(area Rect, axis SplitAxis) (SliderResult, error) {
	if s == nil || !area.valid() {
		return SliderIgnored, ErrRange
	}
	return s.apply(C.go_slider_sync(s.state, area.native(), C.uint32_t(axis)))
}

// Draw clips, syncs and paints the track. Focus highlights the thumb.
// Call Cancel separately when transferring focus.
func (s *Slider) Draw(surface *Surface, area Rect, axis SplitAxis, focused bool, theme Theme) (SliderResult, error) {
	if s == nil || !area.valid() || !theme.valid() {
		return SliderIgnored, ErrRange
	}
	st, err := surface.acquire()
	if err != nil {
		return SliderIgnored, err
	}
	defer st.mu.Unlock()
	return s.apply(C.go_slider_draw(s.state, unsafe.Pointer(st.ptr), area.native(), C.uint32_t(axis), flag(focused), theme.native()))
}

// Handle takes absolute events and at most one matching MousePixels sample.
// Route keys only when focused. Arrows step, Shift+arrows and page keys
// move one page, Home and End jump to the limits. Forward captured motion
// and release even outside the track. Escape, focus loss and pixel scale
// changes restore the pre-drag value. Redraw unless SliderIgnored.
func (s *Slider) Handle(e Event, pixels ...MousePixels) (SliderResult, error) {
	if s == nil {
		return SliderIgnored, ErrRange
	}
	input, err := encodePointerEvent(e, pixels)
	if err != nil {
		return SliderIgnored, err
	}
	return s.apply(C.go_slider_event(s.state, input))
}

// Cancel restores the pre-drag value or returns SliderIgnored when idle.
func (s *Slider) Cancel() SliderResult {
	if !s.Dragging() {
		return SliderIgnored
	}
	r := C.go_slider_cancel(s.state)
	s.state = r.state
	return SliderResult(r.status)
}
