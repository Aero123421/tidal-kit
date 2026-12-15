//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import "errors"

// ErrListStale reports a list or viewport change during a row callback.
var ErrListStale = errors.New("tidal: virtual list changed during draw")

// VirtualList tracks a single selection in a collection with one cell row per
// item. It stores no items. The zero value is empty. Use it on one goroutine.
type VirtualList struct {
	length, selected, offset    int
	viewport                    Canvas
	paintedStart, paintedEnd    int
	stale, canActivate, drawing bool
}

// NewVirtualList selects the first item if length is positive.
func NewVirtualList(length int) *VirtualList {
	var list VirtualList
	list.SetLen(length)
	return &list
}

// Len returns the number of items.
func (l *VirtualList) Len() int { return l.length }

// SetLen updates the count and clamps the selection to the remaining items.
// A nonpositive length empties the list. Call this after a reorder too,
// then request a redraw. Pointer selection pauses until Draw succeeds.
func (l *VirtualList) SetLen(length int) {
	l.stale = true
	if length <= 0 {
		l.length, l.selected, l.offset = 0, 0, 0
		return
	}
	l.length = length
	l.Select(l.selected)
}

// Selected returns the zero-based selection and reports whether an item exists.
// Use ActivationIndex instead when acting on the selected record.
func (l *VirtualList) Selected() (index int, ok bool) {
	return l.selected, l.length > 0
}

// ActivationIndex reports the current selection for Enter or another action.
// It requires a successful Draw with a nonempty viewport that has not
// been resized or closed. Keyboard changes can take effect before the
// next frame. After SetLen, a left press in the stale viewport blocks
// activation until a successful redraw. Pass an empty
// area to Draw when hiding the list. Validate any query separately.
func (l *VirtualList) ActivationIndex() (index int, ok bool) {
	if !l.canActivate || l.height() == 0 {
		return 0, false
	}
	return l.Selected()
}

// Select clamps index to the collection and scrolls it into view.
// It reports whether the selection changed.
func (l *VirtualList) Select(index int) bool {
	if l.length == 0 {
		return false
	}
	if index < 0 {
		index = 0
	} else if index >= l.length {
		index = l.length - 1
	}
	changed := index != l.selected
	if changed && l.drawing {
		l.stale = true
	}
	l.selected = index
	l.reveal()
	return changed
}

func (l *VirtualList) height() int {
	r := l.viewport.Bounds()
	if r.Width == 0 {
		return 0
	}
	return r.Height
}

func (l *VirtualList) reveal() {
	h := l.height()
	if l.offset > l.selected {
		l.offset = l.selected
	}
	if h == 0 {
		return
	}
	// Subtract before adding so even a MaxInt-sized collection fits.
	if l.selected-l.offset >= h {
		l.offset = l.selected - h + 1
	}
	if h >= l.length {
		l.offset = 0
	} else if l.offset > l.length-h {
		l.offset = l.length - h
	}
}

// Visible returns the half-open range [start, end) for the most recent Draw
// geometry and current selection. It returns (0, 0) without a usable viewport.
func (l *VirtualList) Visible() (start, end int) {
	h := l.height()
	if h == 0 {
		return 0, 0
	}
	if h > l.length-l.offset {
		h = l.length - l.offset
	}
	return l.offset, l.offset + h
}

func (l *VirtualList) move(delta int) bool {
	if delta >= l.length-l.selected {
		return l.Select(l.length - 1)
	}
	return l.Select(l.selected + delta)
}

// Handle reports a selection change on unmodified Up, Down, Home, End,
// PageUp, PageDown, left press or vertical wheel press (three items).
// Pointer events must land inside the last clipped viewport. A stale press
// can block ActivationIndex even when Handle returns false. The app owns
// focus, activation and cancellation.
func (l *VirtualList) Handle(e Event) bool {
	if e.Mods != 0 {
		return false
	}
	switch e.Kind {
	case Key:
		if l.length == 0 {
			return false
		}
		page := l.height()
		if page == 0 {
			page = 1
		}
		switch e.Code {
		case Up:
			return l.move(-1)
		case Down:
			return l.move(1)
		case Home:
			return l.Select(0)
		case End:
			return l.Select(l.length - 1)
		case PageUp:
			return l.move(-page)
		case PageDown:
			return l.move(page)
		}
	case Mouse:
		r := l.viewport.Bounds()
		if e.Action != Press || e.X < r.X || e.X >= r.X+r.Width || e.Y < r.Y || e.Y >= r.Y+r.Height {
			return false
		}
		if l.stale {
			// A discarded click may have targeted an entirely different row.
			// Don't submit the fallback selection on a following Enter.
			if e.Button == MouseLeft {
				l.canActivate = false
			}
			return false
		}
		if l.paintedStart == l.paintedEnd {
			return false
		}
		switch e.Button {
		case WheelUp:
			return l.move(-3)
		case WheelDown:
			return l.move(3)
		case MouseLeft:
			// A key can scroll the next frame before it reaches the user.
			if row := e.Y - r.Y; row < l.paintedEnd-l.paintedStart {
				return l.Select(l.paintedStart + row)
			}
		}
	}
	return false
}

// Draw clips area to s, reveals the selection and calls row in ascending
// index order for visible items only. It stops at the first callback error.
// Clear the background before drawing. Paint within each supplied rectangle
// and do not mutate the list or resize the surface from the callback.
// Changing the selection, calling SetLen, nesting Draw or invalidating the
// viewport during painting aborts the frame with ErrListStale. Redraw
// after a resize to restore pointer input and activation.
func (l *VirtualList) Draw(s *Surface, area Rect, row func(*Surface, Rect, int, bool) error) error {
	if l.drawing {
		l.stale = true
		return ErrListStale
	}
	l.canActivate = false
	l.paintedStart, l.paintedEnd = 0, 0
	if row == nil {
		return ErrRange
	}
	view, err := s.View(area)
	if err != nil {
		return err
	}
	l.viewport = view
	l.drawing, l.stale = true, false
	defer func() { l.drawing = false }()
	l.reveal()
	start, end := l.Visible()
	r := l.viewport.Bounds()
	r.Height = 1
	for i := start; i < end; i++ {
		if err := row(s, r, i, i == l.selected); err != nil {
			return err
		}
		if l.stale || s.state != view.surface.state || view.Bounds() == (Rect{}) {
			return ErrListStale
		}
		r.Y++
	}
	l.paintedStart, l.paintedEnd = start, end
	l.canActivate = true
	return nil
}
