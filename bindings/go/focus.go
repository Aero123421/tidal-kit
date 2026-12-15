//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Accept the opaque handle as void * to avoid boxing it per paste byte on Go 1.20.
static uint32_t go_focus_event(void *handle, const uint32_t words[6], tidal_focus_result *out) {
    return tidal_focus_event(handle, words, out);
}

// Avoid boxing the opaque handle on each pointer or focus move on Go 1.20.
static uint32_t go_focus_hit(const void *focus, uint32_t x, uint32_t y) {
    return tidal_focus_hit(focus, x, y);
}
static uint32_t go_focus_button_caption(const void *focus, uint32_t id, const char *label, uint32_t len) {
    return tidal_focus_button_caption(focus, id, label, len);
}
static uint32_t go_focus_neighbor(const void *focus, uint32_t code) {
    return tidal_focus_neighbor(focus, code);
}
static uint32_t go_focus_set(void *focus, uint32_t id) {
    return tidal_focus_set(focus, id);
}
*/
import "C"

import (
	"errors"
	"sync"
	"unicode/utf8"
	"unsafe"
)

// MaxFocusDepth is the maximum number of open dialogs in a SyncPath call.
const MaxFocusDepth = C.TIDAL_FOCUS_MAX_DEPTH

// FocusID identifies a control across layout changes. Zero means no control.
type FocusID uint32

// FocusRegion is an absolute cell rectangle in paint and tab order.
type FocusRegion struct {
	ID          FocusID
	Area        Rect
	Disabled    bool // Block clicks through this region and skip it in traversal.
	Capture     bool // Route motion and release after a left press, even outside.
	Modal       bool // Participate in the dialog instead of the underlying screen.
	PointerOnly bool // Receive pointer events without taking keyboard focus. Use Capture for release confirmation.
}

// FocusResult describes one routed event. Deliver the original Event to
// Target when nonzero, even when Consumed prevents further app shortcuts.
// Mouse coordinates here are local and clamped. Inside distinguishes an
// actual hit from a captured pointer outside the control.
type FocusResult struct {
	Target, Focused, Captured FocusID
	Activated                 FocusID // Button shortcut: unmodified Enter, Space or a left press inside.
	Consumed, Inside          bool
	X, Y                      int
}

// ErrFocusClosed reports use of a closed or uninitialized FocusRouter.
var ErrFocusClosed = errors.New("tidal: closed focus router")

// FocusRouter tracks focus, tab order, modal restoration and pointer capture.
// Copies share one mutex and lifetime. Coordinate events and layout on one
// goroutine. The router never holds a reference to a Surface or widget.
type FocusRouter struct{ state *focusState }

type focusState struct {
	mu      sync.Mutex
	ptr     *C.tidal_focus
	regions []C.tidal_focus_region
	// Each byte of a bracketed paste is an event. Reuse both C buffers under mu.
	event  [6]C.uint32_t
	result C.tidal_focus_result
}

// NewFocusRouter reserves space for 1..1024 regions including modal controls.
// Defer Close on success.
func NewFocusRouter(capacity int) (*FocusRouter, error) {
	if capacity < 1 || capacity > 1024 {
		return nil, ErrRange
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	ptr := C.tidal_focus_create(C.uint32_t(capacity))
	if ptr == nil {
		return nil, ErrMemory
	}
	return &FocusRouter{state: &focusState{ptr: ptr, regions: make([]C.tidal_focus_region, capacity)}}, nil
}

func (r *FocusRouter) acquire() (*focusState, error) {
	if r == nil || r.state == nil {
		return nil, ErrFocusClosed
	}
	st := r.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrFocusClosed
	}
	return st, nil
}

// Close releases the router once across all copies.
func (r *FocusRouter) Close() error {
	st, err := r.acquire()
	if err == nil {
		C.tidal_focus_destroy(st.ptr)
		st.ptr = nil
		st.regions = nil
		st.mu.Unlock()
	}
	return nil
}

// Invalidate retires the painted targets when a pane changes meaning or a
// dialog opens or closes. Request a redraw and call Sync during that draw.
// In between, Handle consumes events without routing them. Focus preferences
// survive, but capture, click confirmation and paste ownership do not.
// It does not flush terminal input or block shortcuts handled before Handle.
// It has no effect before a successful Sync or after a rejected layout.
func (r *FocusRouter) Invalidate() error {
	st, err := r.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_focus_invalidate(st.ptr)
	return nil
}

// Reject a bad layout exactly as the native API would. This also forgets
// the preferred control and returns ErrRange on Handle until the next Sync.
func (st *focusState) rejectLayout() {
	C.tidal_focus_sync(st.ptr, nil, nil, 0, 0)
}

// Sync clips regions to s and returns the focused ID. Call each draw before
// painting controls, including after resize. IDs must be unique and nonzero.
// Changing the size or closing s retires the layout until the next Sync.
// Pointer presses cannot carry across such a resize or to another surface.
// The last region wins overlapping hits. Invalid layouts clear routing.
//
// With modal true, only regions marked Modal can receive events, even if
// none qualify. Sync with modal false and omit those regions to restore the
// prior focus when available. An enabled focused control clipped to zero
// cells suspends focus until it reappears or the user navigates elsewhere.
// A removed or disabled control falls back to the first eligible control.
// A frame with no keyboard targets returns zero and remembers the prior
// ID for the next eligible frame in that layer. PointerOnly regions can
// still receive mouse input and capture while keyboard focus is zero.
func (r *FocusRouter) Sync(s *Surface, regions []FocusRegion, modal bool) (FocusID, error) {
	return r.syncLayout(s, regions, modal, nil)
}

// SyncPath registers a nested dialog layout and returns the focused control.
// Supply up to MaxFocusDepth distinct nonzero dialog IDs, outermost first.
// An empty path means the base screen. Sync with modal=true uses []uint32{1}.
//
// Mark only the top dialog's controls Modal. Keep its path even if all its
// controls are clipped. Popping restores the previous eligible focus.
// Replacing a dialog with a different ID starts it fresh. Call Invalidate
// when transitioning, before the next draw. Invalid paths or regions clear
// routing and saved focus. The router does not retain either slice.
func (r *FocusRouter) SyncPath(s *Surface, regions []FocusRegion, modalIDs []uint32) (FocusID, error) {
	return r.syncLayout(s, regions, false, modalIDs)
}

func (r *FocusRouter) syncLayout(s *Surface, regions []FocusRegion, modal bool, modalIDs []uint32) (FocusID, error) {
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	screen, err := s.acquire()
	if err != nil {
		st.rejectLayout()
		return 0, err
	}
	defer screen.mu.Unlock()
	if len(regions) > len(st.regions) || len(modalIDs) > MaxFocusDepth {
		st.rejectLayout()
		return 0, ErrRange
	}
	for i, region := range regions {
		if !region.Area.valid() {
			st.rejectLayout()
			return 0, ErrRange
		}
		var flags C.uint32_t
		if region.Disabled {
			flags |= C.TIDAL_FOCUS_DISABLED
		}
		if region.Capture {
			flags |= C.TIDAL_FOCUS_CAPTURE
		}
		if region.Modal {
			flags |= C.TIDAL_FOCUS_MODAL
		}
		if region.PointerOnly {
			flags |= C.TIDAL_FOCUS_POINTER_ONLY
		}
		st.regions[i] = C.tidal_focus_region{id: C.uint32_t(region.ID), area: region.Area.native(), flags: flags}
	}
	data, count := unsafe.SliceData(st.regions), C.uint32_t(len(regions))
	var ok C.uint32_t
	if len(modalIDs) == 0 {
		ok = C.tidal_focus_sync(st.ptr, screen.ptr, data, count, flag(modal))
	} else {
		// Native sync borrows the pointer-free slice only for this call.
		path := (*C.uint32_t)(unsafe.Pointer(unsafe.SliceData(modalIDs)))
		ok = C.tidal_focus_sync_path(st.ptr, screen.ptr, data, count, path, C.uint32_t(len(modalIDs)))
	}
	if ok != 1 {
		return 0, ErrRange
	}
	return FocusID(C.tidal_focus_current(st.ptr)), nil
}

// Current returns the focused ID or zero when no control is eligible.
func (r *FocusRouter) Current() (FocusID, error) {
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return FocusID(C.tidal_focus_current(st.ptr)), nil
}

// Captured returns the pointer capture owner or zero. Unlike Pressed, it
// includes a drag outside its control. Check after Sync to cancel a gesture
// whose control has lost capture. After Handle use FocusResult.Captured.
func (r *FocusRouter) Captured() (FocusID, error) {
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return FocusID(C.tidal_focus_captured(st.ptr)), nil
}

// Pressed returns the captured ID while the left button is held over its
// original topmost control, or zero. Dragging out clears the visual cue.
// Dragging back in restores it. Read after Sync to paint held feedback.
func (r *FocusRouter) Pressed() (FocusID, error) {
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return FocusID(C.tidal_focus_pressed(st.ptr)), nil
}

// Confirmed returns the ID confirmed by the last Handle, or zero. Compare
// it to a button's ID immediately after Handle, before another event, Sync
// or Set. Reading it does not consume it. Plain Enter and Space confirm the
// focused control. A left release confirms a Capture region only when the
// same control is topmost at press and release. Use Activated instead for
// actions that should run on press. PointerOnly regions can confirm only
// by release. Provide a keyboard shortcut for the same action.
func (r *FocusRouter) Confirmed() (FocusID, error) {
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return FocusID(C.tidal_focus_confirmed(st.ptr)), nil
}

// Caption describes how much of a centered button label is visible.
type Caption uint8

const (
	CaptionHidden  Caption = C.TIDAL_CAPTION_HIDDEN  // No whole non-space glyph is exposed.
	CaptionPartial Caption = C.TIDAL_CAPTION_PARTIAL // Some of the label is clipped or covered.
	CaptionFull    Caption = C.TIDAL_CAPTION_FULL    // The entire label fits and is exposed.
)

// ButtonCaption checks the original label passed to Button or ButtonState
// against the last Sync. It uses geometry only, so register every overlay in
// paint order. Missing, disabled or stale targets, padding alone and a lone
// truncation mark yield CaptionHidden. Invalid UTF-8 or more than MaxText
// bytes returns CaptionHidden and ErrRange.
//
// For an irreversible action, require both Confirmed matching id and
// CaptionFull immediately after Handle, before changing the layout.
func (r *FocusRouter) ButtonCaption(id FocusID, label string) (Caption, error) {
	if len(label) > MaxText || !utf8.ValidString(label) {
		return CaptionHidden, ErrRange
	}
	st, err := r.acquire()
	if err != nil {
		return CaptionHidden, err
	}
	defer st.mu.Unlock()
	return Caption(C.go_focus_button_caption(unsafe.Pointer(st.ptr), C.uint32_t(id),
		(*C.char)(unsafe.Pointer(unsafe.StringData(label))), C.uint32_t(len(label)))), nil
}

// Hit returns the topmost enabled control at an absolute cell in the
// active layer, or zero on a miss. Disabled regions block hits below.
// Hit ignores capture and leaves focus and capture unchanged.
func (r *FocusRouter) Hit(x, y int) (FocusID, error) {
	if !valid(x, y) {
		return 0, ErrRange
	}
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return FocusID(C.go_focus_hit(unsafe.Pointer(st.ptr), C.uint32_t(x), C.uint32_t(y))), nil
}

// Neighbor returns the next focusable ID in the direction Up, Down, Left or
// Right without changing focus or capture. It returns zero for other keys,
// missing or stale layouts, no current focus or no neighbor. It never wraps.
//
// The search uses the clipped rectangles in the active layer. Controls beyond
// the current edge that overlap on the perpendicular axis take priority.
// Ties use distance to the edge, then center offset, then registration order.
func (r *FocusRouter) Neighbor(code KeyCode) (FocusID, error) {
	return r.neighbor(code, false)
}

// MoveFocus focuses the Neighbor in one operation and returns its ID.
// With no neighbor it returns zero and leaves the router unchanged.
// Call after Handle only for arrows your control leaves unused.
func (r *FocusRouter) MoveFocus(code KeyCode) (FocusID, error) {
	return r.neighbor(code, true)
}

func (r *FocusRouter) neighbor(code KeyCode, move bool) (FocusID, error) {
	st, err := r.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	id := FocusID(C.go_focus_neighbor(unsafe.Pointer(st.ptr), C.uint32_t(code)))
	if move && id != 0 {
		if err := st.set(id); err != nil {
			return 0, err
		}
	}
	return id, nil
}

// Set focuses a visible, enabled control in the active layer.
// A PointerOnly region returns ErrRange and leaves focus unchanged.
func (r *FocusRouter) Set(id FocusID) error {
	st, err := r.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	return st.set(id)
}

func (st *focusState) set(id FocusID) error {
	if C.go_focus_set(unsafe.Pointer(st.ptr), C.uint32_t(id)) != 1 {
		return ErrRange
	}
	return nil
}

// Bounds returns the clipped area of an eligible control, including a
// PointerOnly region, or ok=false.
func (r *FocusRouter) Bounds(id FocusID) (area Rect, ok bool, err error) {
	st, err := r.acquire()
	if err != nil {
		return Rect{}, false, err
	}
	defer st.mu.Unlock()
	var out C.tidal_rect
	if C.tidal_focus_bounds(st.ptr, C.uint32_t(id), &out) != 1 {
		return Rect{}, false, nil
	}
	return rectFrom(out), true, nil
}

// Handle routes a decoded event and advances focus on Tab or Shift+Tab.
// Arrows route to the focused control. Use MoveFocus to opt into navigation.
// Pass absolute events unchanged to widgets. Redraw when focus changes.
// If a paste loses its target, the router drops its remaining bytes and end.
// Discard any pending paste on the old widget with a blur and PasteEnd.
func (r *FocusRouter) Handle(e Event) (FocusResult, error) {
	raw, err := encodeEvent(e)
	if err != nil {
		return FocusResult{}, err
	}
	st, err := r.acquire()
	if err != nil {
		return FocusResult{}, err
	}
	defer st.mu.Unlock()
	st.event = raw
	out := &st.result
	if C.go_focus_event(unsafe.Pointer(st.ptr), &st.event[0], out) != 1 {
		return FocusResult{}, ErrRange
	}
	result := FocusResult{
		Target: FocusID(out.target), Focused: FocusID(out.focused), Captured: FocusID(out.captured),
		Consumed: out.consumed != 0, Inside: out.inside != 0, X: int(out.x), Y: int(out.y),
	}
	if e.Kind == Mouse && e.Button == MouseLeft && e.Action == Press && result.Inside ||
		e.Kind == Key && e.Mods == 0 && (e.Code == Enter || (e.Code == Char && e.Rune == ' ')) {
		result.Activated = result.Target
	}
	return result, nil
}
