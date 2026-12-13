//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Pass plain values across cgo. The native calls borrow C stack storage,
// so layout and motion events don't require heap-allocated Go buffers.
typedef struct { tidal_split state; tidal_rect areas[3]; uint32_t ok; } go_split_layout;
typedef struct { uint32_t words[6]; } go_split_input;
typedef struct { tidal_split state; uint32_t status; } go_split_result;

static go_split_layout go_split_place(tidal_split state, tidal_rect area, uint32_t axis,
        uint32_t first, uint32_t second, uint32_t percent, uint32_t narrow) {
    go_split_layout out = {0};
    out.state = state;
    out.ok = tidal_split_layout(&out.state, &area, axis, first, second, percent, narrow, out.areas);
    return out;
}

static go_split_result go_split_handle(tidal_split state, go_split_input event, uint32_t focused) {
    go_split_result out = {0};
    out.state = state;
    out.status = tidal_split_event(&out.state, event.words, focused);
    return out;
}
*/
import "C"

// SplitAxis selects the direction in which the panes are arranged.
type SplitAxis uint32

const (
	SplitColumns SplitAxis = C.TIDAL_COLUMNS // left and right
	SplitRows    SplitAxis = C.TIDAL_ROWS    // top and bottom
)

// SplitOptions describes the panes on either side of a one-cell divider.
// Zero values request equal columns, at least one cell per pane.
type SplitOptions struct {
	Axis                SplitAxis
	MinFirst, MinSecond int  // cells along Axis, 1..MaxAxis (default 1)
	InitialPercent      int  // first pane's share excluding the divider, 1..99 (default 50)
	KeepSecond          bool // Show the second pane alone when both cannot fit.
}

// SplitLayout holds disjoint, absolute rectangles. Paint the divider yourself.
// The divider and hidden pane are empty when the area is too small.
type SplitLayout struct {
	First, Divider, Second Rect
}

// Split is a resizable pair of panes. Keep one per divider on the app
// goroutine. Its zero value is ready to use. Copies are independent and
// require no cleanup.
type Split struct{ state C.tidal_split }

// Layout places the panes and records their geometry for Handle. Call it
// on every draw. Changing the area or options cancels a drag. An empty
// area hides the split. Each axis must lie within 0..MaxAxis, endpoints
// included. Invalid arguments return ErrRange and leave the split unchanged.
func (s *Split) Layout(area Rect, opts SplitOptions) (SplitLayout, error) {
	if s == nil || !area.valid() || !valid(opts.MinFirst, opts.MinSecond, opts.InitialPercent) {
		return SplitLayout{}, ErrRange
	}
	if opts.MinFirst == 0 {
		opts.MinFirst = 1
	}
	if opts.MinSecond == 0 {
		opts.MinSecond = 1
	}
	if opts.InitialPercent == 0 {
		opts.InitialPercent = 50
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return SplitLayout{}, ErrABI
	}
	out := C.go_split_place(s.state, area.native(), C.uint32_t(opts.Axis),
		C.uint32_t(opts.MinFirst), C.uint32_t(opts.MinSecond), C.uint32_t(opts.InitialPercent), flag(opts.KeepSecond))
	if out.ok != 1 {
		return SplitLayout{}, ErrRange
	}
	s.state = out.state
	return SplitLayout{First: rectFrom(out.areas[0]), Divider: rectFrom(out.areas[1]), Second: rectFrom(out.areas[2])}, nil
}

// Handle applies one event to the last layout and reports whether it was
// consumed. Pass absolute mouse events, including motion and release outside
// the divider. When focused, arrows on the split axis move one cell (five
// with Shift), Home and End jump to the limits, and Enter resets the split.
// A middle press also resets it. Until Layout, valid events are ignored.
//
// Esc cancels a drag even without focus. Focus loss and PasteBegin also
// roll back a drag but return false so other controls receive the event.
// Redraw on consumption or when a drag ends.
func (s *Split) Handle(e Event, focused bool) (bool, error) {
	if s == nil {
		return false, ErrRange
	}
	raw, err := encodeEvent(e)
	if err != nil {
		return false, err
	}
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return false, ErrABI
	}
	out := C.go_split_handle(s.state, C.go_split_input{words: raw}, flag(focused))
	if out.status > 1 {
		return false, ErrRange
	}
	s.state = out.state
	return out.status == 1, nil
}

// Position returns the preferred first pane share in basis points, where
// 5250 means 52.5% and zero uses InitialPercent. During a drag this value
// is tentative. Persist it only after the drag ends.
func (s *Split) Position() int {
	if s == nil {
		return 0
	}
	return int(s.state.position)
}

// SetPosition restores a saved share (1..9999 basis points) or resets it
// to the initial percentage (0). It clears the drag and cached geometry.
// Call Layout again before processing more events.
func (s *Split) SetPosition(position int) error {
	if s == nil || position < 0 || position > 9999 {
		return ErrRange
	}
	s.state = C.tidal_split{position: C.uint32_t(position)}
	return nil
}

// Dragging reports whether a left-button drag is active.
func (s *Split) Dragging() bool { return s != nil && s.state.dragging != 0 }
