//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"fmt"
	"math"
	"testing"
)

func ExampleSplit() {
	var panes Split
	area := Rect{Width: 41, Height: 8}
	opts := SplitOptions{MinFirst: 8, MinSecond: 12, InitialPercent: 40, KeepSecond: true}
	layout, err := panes.Layout(area, opts)
	if err != nil {
		panic(err)
	}
	fmt.Println(layout.First.Width, layout.Divider.Width, layout.Second.Width)
	used, err := panes.Handle(Event{Kind: Key, Code: Right, Mods: Shift}, true)
	if err != nil {
		panic(err)
	}
	if used {
		layout, err = panes.Layout(area, opts)
		if err != nil {
			panic(err)
		}
		fmt.Println(layout.First.Width, layout.Divider.Width, layout.Second.Width)
	}
	// Output:
	// 16 1 24
	// 21 1 19
}

func placeSplit(t *testing.T, s *Split, area Rect, opts SplitOptions) SplitLayout {
	t.Helper()
	got, err := s.Layout(area, opts)
	check(t, err)
	return got
}

func sendSplit(t *testing.T, s *Split, e Event, focused, want bool) {
	t.Helper()
	used, err := s.Handle(e, focused)
	check(t, err)
	if used != want {
		t.Fatalf("Handle(%+v, %t) consumed=%t, want %t", e, focused, used, want)
	}
}

func TestSplitColumnsAndResize(t *testing.T) {
	var s Split
	area := Rect{5, 2, 41, 10}
	opts := SplitOptions{MinFirst: 8, MinSecond: 12, InitialPercent: 40, KeepSecond: true}
	first := placeSplit(t, &s, area, opts)
	want := SplitLayout{Rect{5, 2, 16, 10}, Rect{21, 2, 1, 10}, Rect{22, 2, 24, 10}}
	if first != want || s.Position() != 0 {
		t.Fatal(first, s.Position())
	}
	sendSplit(t, &s, Event{Kind: Key, Code: Right, Mods: Shift}, true, true)
	if pos := s.Position(); pos != 5250 {
		t.Fatal(pos)
	}
	moved := placeSplit(t, &s, area, opts)
	if moved.First.Width != 21 || moved.Divider.X != 26 {
		t.Fatal(moved)
	}

	sendSplit(t, &s, Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 26, Y: 5}, false, true)
	sendSplit(t, &s, Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 100, Y: 5}, false, true)
	dragged := placeSplit(t, &s, area, opts)
	if !s.Dragging() || s.Position() != 7000 || dragged.First.Width != 28 || dragged.Second.Width != 12 {
		t.Fatal(dragged, s.Position(), s.Dragging())
	}
	sendSplit(t, &s, Event{Kind: Key, Code: Escape}, false, true)
	if s.Dragging() || s.Position() != 5250 {
		t.Fatal("escape did not roll back")
	}
	narrow := Rect{5, 2, 20, 10}
	small := placeSplit(t, &s, narrow, opts)
	if small.Second != narrow || small.Divider.Width != 0 || small.First.Width != 0 {
		t.Fatal(small)
	}
	if got := placeSplit(t, &s, area, opts); got != moved {
		t.Fatalf("lost preference on resize: %+v", got)
	}
	sendSplit(t, &s, Event{Kind: Key, Code: Enter}, true, true)
	if s.Position() != 0 || placeSplit(t, &s, area, opts) != first {
		t.Fatal("reset did not restore initial share")
	}
}

func TestSplitRowsAndSavedPosition(t *testing.T) {
	var s Split
	area := Rect{3, 4, 9, 21}
	opts := SplitOptions{Axis: SplitRows}
	down := Event{Kind: Key, Code: Down}
	sendSplit(t, &s, down, true, false)
	got := placeSplit(t, &s, area, opts)
	if got != (SplitLayout{Rect{3, 4, 9, 10}, Rect{3, 14, 9, 1}, Rect{3, 15, 9, 10}}) {
		t.Fatal(got)
	}
	sendSplit(t, &s, down, false, false)
	for _, key := range []Event{
		{Kind: Key, Code: Right},
		{Kind: Key, Code: Down, Mods: Alt},
		{Kind: Key, Code: Up, Mods: Ctrl},
	} {
		sendSplit(t, &s, key, true, false)
	}
	sendSplit(t, &s, down, true, true)
	if s.Position() != 5500 {
		t.Fatal(s.Position())
	}
	other := s
	sendSplit(t, &other, Event{Kind: Key, Code: Home}, true, true)
	if other.Position() != 500 || s.Position() != 5500 {
		t.Fatal("copies share state")
	}
	sendSplit(t, &other, Event{Kind: Key, Code: End}, true, true)
	if other.Position() != 9500 {
		t.Fatal(other.Position())
	}

	check(t, other.SetPosition(s.Position()))
	sendSplit(t, &other, down, true, false)
	if got := placeSplit(t, &other, area, opts); got.First.Height != 11 {
		t.Fatal(got)
	}
	sendSplit(t, &other, Event{Kind: Mouse, Button: MouseMiddle, Action: Press, X: 4, Y: 15}, false, true)
	if other.Position() != 0 {
		t.Fatal(other.Position())
	}
	check(t, s.SetPosition(0))
	sendSplit(t, &s, down, true, false)
	tiny := Rect{3, 4, 9, 2}
	if got := placeSplit(t, &s, tiny, opts); got.First != tiny || got.Second.Height != 0 || got.Divider.Height != 0 {
		t.Fatal(got)
	}
}

func TestSplitDragCancellation(t *testing.T) {
	var s Split
	area := Rect{Width: 21, Height: 5}
	check(t, s.SetPosition(2500))
	placeSplit(t, &s, area, SplitOptions{})
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 5, Y: 1}
	move := Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 15, Y: 1}
	sendSplit(t, &s, press, false, true)
	sendSplit(t, &s, move, false, true)
	if !s.Dragging() || s.Position() != 7500 {
		t.Fatal("drag did not start")
	}
	for _, e := range []Event{{Kind: Focus}, {Kind: PasteBegin}} {
		other := s
		sendSplit(t, &other, e, false, false)
		if other.Position() != 2500 || other.Dragging() {
			t.Fatalf("did not cancel on %+v", e)
		}
	}
	for _, tc := range []struct {
		area Rect
		opts SplitOptions
	}{
		{Rect{Width: 22, Height: 5}, SplitOptions{}},
		{area, SplitOptions{MinFirst: 2}},
		{Rect{}, SplitOptions{}},
	} {
		other := s
		placeSplit(t, &other, tc.area, tc.opts)
		if other.Dragging() || other.Position() != 2500 {
			t.Fatal("layout change retained temporary position")
		}
	}
	check(t, s.SetPosition(5000))
	sendSplit(t, &s, press, false, false)
	if s.Dragging() || s.Position() != 5000 {
		t.Fatal("restoring a preference retained capture")
	}
}

func TestSplitWithFocusCapture(t *testing.T) {
	var s Split
	router, screen := newRouter(t, 3), surface(t)
	area := Rect{5, 2, 21, 5}
	syncSplit := func() {
		panes := placeSplit(t, &s, area, SplitOptions{})
		_, err := router.Sync(screen, []FocusRegion{
			{ID: 1, Area: panes.First},
			{ID: 2, Area: panes.Divider, Capture: true},
			{ID: 3, Area: panes.Second},
		}, false)
		check(t, err)
	}
	syncSplit()
	for _, e := range []Event{
		{Kind: Mouse, Button: MouseLeft, Action: Press, X: 15, Y: 4},
		{Kind: Mouse, Button: MouseLeft, Action: Move, X: 19, Y: 7},
		{Kind: Mouse, Button: MouseLeft, Action: Release, X: 19, Y: 7},
	} {
		r := route(t, router, e)
		if r.Target != 2 {
			t.Fatal(r)
		}
		sendSplit(t, &s, e, r.Focused == 2, true)
		syncSplit()
	}
	if s.Dragging() || s.Position() != 7000 {
		t.Fatal(s.Dragging(), s.Position())
	}
}

func TestSplitInvalidArguments(t *testing.T) {
	var s Split
	area := Rect{Width: 21, Height: 9}
	placeSplit(t, &s, Rect{MaxAxis, MaxAxis, 0, 0}, SplitOptions{MinFirst: MaxAxis, MinSecond: MaxAxis})
	placeSplit(t, &s, area, SplitOptions{})
	before := s
	for _, bad := range []Rect{
		{X: -1}, {Height: -1}, {X: MaxAxis, Width: 1}, {Y: MaxAxis, Height: 1}, {Width: math.MaxInt},
	} {
		if _, err := s.Layout(bad, SplitOptions{}); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	for _, bad := range []SplitOptions{
		{MinFirst: -1}, {MinSecond: MaxAxis + 1}, {MinFirst: math.MaxInt}, {InitialPercent: 100}, {InitialPercent: -1}, {Axis: 2},
	} {
		if _, err := s.Layout(area, bad); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	for _, n := range []int{-1, 10000, math.MaxInt} {
		if err := s.SetPosition(n); err != ErrRange {
			t.Fatal(n, err)
		}
	}
	if _, err := s.Handle(Event{Kind: Mouse, X: -1}, true); err != ErrRange {
		t.Fatal(err)
	}
	if s != before {
		t.Fatal("invalid inputs changed the split")
	}
	for _, n := range []int{1, 9999} {
		check(t, s.SetPosition(n))
		placeSplit(t, &s, area, SplitOptions{})
		if s.Position() != n {
			t.Fatal("clamping overwrote the preferred share")
		}
	}
}

func BenchmarkSplitDrag(b *testing.B) {
	var s Split
	area := Rect{Width: 81, Height: 24}
	if _, err := s.Layout(area, SplitOptions{}); err != nil {
		b.Fatal(err)
	}
	if ok, err := s.Handle(Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 40, Y: 8}, false); err != nil || !ok {
		b.Fatal(ok, err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		e := Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 39 + i%3, Y: 8}
		if _, err := s.Handle(e, false); err != nil {
			b.Fatal(err)
		}
		if _, err := s.Layout(area, SplitOptions{}); err != nil {
			b.Fatal(err)
		}
	}
}
