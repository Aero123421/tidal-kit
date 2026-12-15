//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"errors"
	"math"
	"strings"
	"testing"
)

func TestVirtualListClippedRows(t *testing.T) {
	s := surface(t)
	list := NewVirtualList(100_000)
	if !list.Handle(Event{Kind: Key, Code: End}) {
		t.Fatal("cannot navigate before drawing")
	}
	// Only the lower right 3x4 cells of the requested rectangle fit.
	count := 0
	check(t, list.Draw(s, Rect{37, 4, 90, 100}, func(grid *Surface, row Rect, i int, selected bool) error {
		if grid != s || row != (Rect{37, 4 + count, 3, 1}) || i != 99_996+count || selected != (count == 3) {
			t.Fatalf("row %d %+v index=%d selected=%v", count, row, i, selected)
		}
		count++
		return grid.Label(row, "海A界", AlignLeft, DefaultTheme())
	}))
	snapshot, err := s.Snapshot()
	check(t, err)
	if count != 4 || strings.Count(snapshot, "海…") != 4 || strings.Contains(snapshot, "界") {
		t.Fatalf("callbacks=%d grid=%q", count, snapshot)
	}
	for _, e := range []Event{
		{Kind: Key, Code: End}, {Kind: Key, Code: Up, Mods: Shift}, {Kind: Key, Code: Enter},
		{Kind: Mouse, Button: WheelUp, X: 40, Y: 5}, {Kind: Mouse, Button: WheelUp, X: 37, Y: 8},
		{Kind: Mouse, Button: MouseLeft, X: 36, Y: 4}, {Kind: Mouse, Button: MouseLeft, X: 37, Y: 3},
		{Kind: Mouse, Button: MouseLeft, Action: Release, X: 37, Y: 4}, {Kind: Mouse, Button: MouseLeft, Mods: Ctrl, X: 37, Y: 4},
	} {
		if list.Handle(e) {
			t.Fatalf("handled %+v", e)
		}
	}
	for _, step := range []struct {
		e    Event
		want int
	}{
		{Event{Kind: Mouse, Button: MouseLeft, X: 39, Y: 5}, 99_997},
		{Event{Kind: Mouse, Button: WheelUp, X: 37, Y: 4}, 99_994},
		{Event{Kind: Mouse, Button: WheelDown, X: 38, Y: 6}, 99_997},
		{Event{Kind: Key, Code: PageUp}, 99_993},
		{Event{Kind: Key, Code: Home}, 0},
		{Event{Kind: Key, Code: PageDown}, 4},
		{Event{Kind: Key, Code: Up}, 3},
		{Event{Kind: Key, Code: Down}, 4},
	} {
		if !list.Handle(step.e) {
			t.Fatalf("ignored %+v", step.e)
		}
		if i, ok := list.Selected(); !ok || i != step.want {
			t.Fatalf("after %+v got %d, %v", step, i, ok)
		}
	}
}

func TestVirtualListResizeAndShrink(t *testing.T) {
	s := surface(t)
	var list VirtualList
	draw := func(area Rect, start, end int) {
		t.Helper()
		count := 0
		check(t, list.Draw(s, area, func(_ *Surface, _ Rect, i int, selected bool) error {
			count++
			return nil
		}))
		if a, b := list.Visible(); a != start || b != end || count != end-start {
			t.Fatalf("visible [%d,%d), callbacks=%d, want [%d,%d)", a, b, count, start, end)
		}
	}
	draw(s.Area(), 0, 0)
	list.SetLen(math.MaxInt)
	list.Select(math.MaxInt)
	draw(s.Area(), math.MaxInt-8, math.MaxInt)
	if list.Handle(Event{Kind: Key, Code: PageDown}) {
		t.Fatal("overflow")
	}
	list.SetLen(50)
	draw(s.Area(), 42, 50)
	check(t, s.Resize(20, 2))
	draw(s.Area(), 48, 50)
	draw(Rect{20, 0, 20, 2}, 0, 0)
	list.Select(20)
	draw(Rect{0, 0, 20, 0}, 0, 0)
	draw(s.Area(), 20, 22)
	list.Select(49)
	check(t, s.Resize(20, 8))
	draw(s.Area(), 42, 50)
	list.SetLen(2)
	draw(s.Area(), 0, 2)
	if i, ok := list.Selected(); i != 1 || !ok {
		t.Fatal(i, ok)
	}
	list.Select(-1)
	if list.Handle(Event{Kind: Mouse, Button: MouseLeft, Y: 2}) {
		t.Fatal("clicked blank row")
	}
	list.SetLen(-1)
	if _, ok := list.Selected(); list.Len() != 0 || ok || list.Handle(Event{Kind: Key, Code: Down}) {
		t.Fatal("empty list has selection")
	}
	draw(s.Area(), 0, 0)
	list.SetLen(5)
	draw(s.Area(), 0, 5)
	if i, ok := list.Selected(); i != 0 || !ok {
		t.Fatal(i, ok)
	}
}

func TestVirtualListDrawErrors(t *testing.T) {
	s := surface(t)
	list := NewVirtualList(10)
	want := errors.New("row failed")
	count := 0
	row := func(*Surface, Rect, int, bool) error { count++; return want }
	if err := list.Draw(s, s.Area(), row); err != want || count != 1 {
		t.Fatal(err, count)
	}
	if err := list.Draw(s, s.Area(), nil); err != ErrRange {
		t.Fatal(err)
	}
	if err := list.Draw(s, Rect{X: -1}, row); err != ErrRange {
		t.Fatal(err)
	}
	check(t, s.Close())
	if err := list.Draw(s, Rect{}, row); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestClickUsesOnlyCompletedPaint(t *testing.T) {
	s := surface(t)
	list := NewVirtualList(100)
	bounds := Rect{0, 0, 20, 3}
	draw := func(*Surface, Rect, int, bool) error { return nil }
	check(t, list.Draw(s, bounds, draw))
	if !list.Handle(Event{Kind: Key, Code: End}) || !list.Handle(Event{Kind: Mouse, Button: MouseLeft}) {
		t.Fatal("missed End or click")
	}
	if index, ok := list.ActivationIndex(); !ok || index != 0 {
		t.Fatalf("clicked visible row 0 and selected %d", index)
	}
	click := Event{Kind: Mouse, Button: MouseLeft, Y: 1}
	list.SetLen(100)
	if list.Handle(click) {
		t.Fatal("clicked before redraw after reorder")
	}
	check(t, list.Draw(s, bounds, draw))
	failed := func(*Surface, Rect, int, bool) error { return ErrRange }
	if list.Draw(s, bounds, failed) == nil || list.Handle(click) {
		t.Fatal("clicked after a failed draw")
	}
}

func TestVirtualListActivationViewport(t *testing.T) {
	s := surface(t)
	list := NewVirtualList(2)
	row := func(*Surface, Rect, int, bool) error { return nil }
	blocked := func() {
		t.Helper()
		if i, ok := list.ActivationIndex(); ok {
			t.Fatalf("unexpected activation at %d", i)
		}
	}
	blocked()
	for _, hidden := range []Rect{{40, 0, 1, 1}, {0, 8, 1, 1}, {}} {
		check(t, list.Draw(s, s.Area(), row))
		if i, ok := list.ActivationIndex(); !ok || i != 0 {
			t.Fatal(i, ok)
		}
		check(t, list.Draw(s, hidden, row))
		blocked()
	}
	check(t, list.Draw(s, s.Area(), row))
	if err := list.Draw(s, s.Area(), func(_ *Surface, _ Rect, i int, _ bool) error {
		blocked()
		if i == 1 {
			return ErrRange
		}
		return nil
	}); err != ErrRange {
		t.Fatal(err)
	}
	blocked()
	check(t, list.Draw(s, s.Area(), row))
	if err := list.Draw(s, s.Area(), nil); err != ErrRange {
		t.Fatal(err)
	}
	blocked()

	// A visible empty result set can be repopulated and submitted in one batch.
	list.SetLen(0)
	check(t, list.Draw(s, s.Area(), row))
	blocked()
	list.SetLen(math.MaxInt)
	list.Handle(Event{Kind: Key, Code: End})
	if i, ok := list.ActivationIndex(); !ok || i != math.MaxInt-1 {
		t.Fatal(i, ok)
	}
}

func TestVirtualListActivationAfterReorder(t *testing.T) {
	s := surface(t)
	list := NewVirtualList(2)
	draw := func() {
		t.Helper()
		check(t, list.Draw(s, Rect{37, 4, 90, 100}, func(*Surface, Rect, int, bool) error { return nil }))
	}
	draw()
	list.SetLen(2)
	for _, e := range []Event{
		{Kind: Mouse, Button: MouseLeft, X: 40, Y: 4},
		{Kind: Mouse, Button: MouseLeft, X: 37, Y: 8},
		{Kind: Mouse, Button: MouseLeft, X: 36, Y: 4},
		{Kind: Mouse, Button: MouseLeft, X: 37, Y: 3},
		{Kind: Mouse, Button: MouseLeft, X: 37, Y: 4, Mods: Shift},
		{Kind: Mouse, Button: MouseLeft, X: 37, Y: 4, Action: Release},
		{Kind: Mouse, Button: MouseLeft, X: 37, Y: 4, Action: Move},
		{Kind: Mouse, Button: MouseRight, X: 37, Y: 4},
		{Kind: Mouse, Button: WheelDown, X: 37, Y: 4},
	} {
		if list.Handle(e) {
			t.Fatalf("handled %+v", e)
		}
		if i, ok := list.ActivationIndex(); !ok || i != 0 {
			t.Fatalf("activation after %+v: %d %v", e, i, ok)
		}
	}
	// Clicking even the current row before repaint blocks a following Enter.
	if list.Handle(Event{Kind: Mouse, Button: MouseLeft, X: 37, Y: 4}) {
		t.Fatal("selection changed")
	}
	list.Handle(Event{Kind: Key, Code: Down})
	list.SetLen(3)
	if i, ok := list.Selected(); !ok || i != 1 {
		t.Fatal(i, ok)
	}
	if _, ok := list.ActivationIndex(); ok {
		t.Fatal("navigation or edits cleared the guard")
	}
	draw()
	if i, ok := list.ActivationIndex(); !ok || i != 1 {
		t.Fatal(i, ok)
	}
	list.SetLen(0)
	list.Handle(Event{Kind: Mouse, Button: MouseLeft, X: 39, Y: 7})
	list.SetLen(1)
	if _, ok := list.ActivationIndex(); ok {
		t.Fatal("stale press on a blank row did not block activation")
	}
}

func TestVirtualListSurfaceLifetime(t *testing.T) {
	s := surface(t)
	l := NewVirtualList(5)
	row := func(*Surface, Rect, int, bool) error { return nil }
	for _, change := range []func(){
		func() { check(t, s.Resize(5, 2)); check(t, s.Resize(40, 8)) },
		func() { check(t, s.Close()) },
	} {
		check(t, l.Draw(s, s.Area(), row))
		change()
		if i, ok := l.ActivationIndex(); ok {
			t.Fatalf("stale activation %d", i)
		}
		if l.Handle(Event{Kind: Mouse, Button: MouseLeft, Y: 1}) {
			t.Fatal("stale click")
		}
	}
}

func TestVirtualListCallbackMutation(t *testing.T) {
	s := surface(t)
	l := NewVirtualList(5)
	for _, change := range []func(){
		func() { l.Select(4) },
		func() { l.Select(4); l.Select(0) },
		func() {
			if err := l.Draw(s, s.Area(), nil); err != ErrListStale {
				t.Fatal(err)
			}
		},
		func() { l.SetLen(5) },
		func() { l.SetLen(0) },
		func() { check(t, s.Resize(10, 4)); check(t, s.Resize(40, 8)) },
		func() { check(t, s.Close()) },
	} {
		l.SetLen(5)
		l.Select(0)
		calls := 0
		err := l.Draw(s, Rect{Width: 10, Height: 2}, func(*Surface, Rect, int, bool) error {
			calls++
			change()
			return nil
		})
		if err != ErrListStale || calls != 1 {
			t.Fatal("continued after callback mutation", calls, err)
		}
		if i, ok := l.ActivationIndex(); ok || l.Handle(Event{Kind: Mouse, Button: MouseLeft, Y: 1}) {
			t.Fatal("stale frame", i, ok)
		}
	}
}
