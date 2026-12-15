//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"testing"
	"time"
)

func TestInlineScreenPhysicalResize(t *testing.T) {
	app := new(screenProbe)
	opts := Options{Terminal: TerminalOptions{ControllingTTY: true, InlineRows: 2}}
	s, err := NewTestScreen(app, 5, 20, opts)
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	const grid = "海0  \n     "
	wantGrid(t, s, grid)
	wantStep(t, s, time.Hour, false, false)

	// The prompt can move even though the grid stays two rows high.
	check(t, s.Resize(5, 8))
	wantGrid(t, s, grid)
	wantStep(t, s, 0, true, true)
	check(t, s.Resize(5, 8))
	wantStep(t, s, 0, false, false)
	check(t, s.Resize(5, 1))
	wantGrid(t, s, "     ")
	wantStep(t, s, 0, true, true)
	wantGrid(t, s, "海0  ")
	check(t, s.Resize(3, 10))
	wantGrid(t, s, "   \n   ")
	wantStep(t, s, 0, true, true)
	wantGrid(t, s, "海0\n   ")
}

func TestInlineScreenBounds(t *testing.T) {
	app := new(screenProbe)
	for _, opts := range []Options{
		{Terminal: TerminalOptions{InlineRows: -1}},
		{Terminal: TerminalOptions{InlineRows: MaxAxis + 1}},
		{Terminal: TerminalOptions{InlineRows: 1}, Mouse: true},
	} {
		if _, err := NewTestScreen(app, 5, 8, opts); err != ErrRange {
			t.Fatalf("options %+v: %v", opts, err)
		}
	}
	opts := Options{Terminal: TerminalOptions{InlineRows: 2}}
	s, err := NewTestScreen(app, 5, 20, opts)
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	for _, size := range [][2]int{{5, 0}, {5, -1}, {5, MaxAxis + 1}, {5, math.MaxInt}, {0, 10}, {MaxAxis + 1, 10}} {
		w, h := size[0], size[1]
		if _, err := NewTestScreen(app, w, h, opts); err != ErrSize {
			t.Fatalf("new %v: %v", size, err)
		}
		if err := s.Resize(w, h); err != ErrSize {
			t.Fatalf("resize %v: %v", size, err)
		}
		check(t, s.Resize(5, 20))
		wantStep(t, s, 0, false, false)
		wantGrid(t, s, "海0  \n     ")
	}
	// Only the clipped grid consumes cells. Both physical axes are bounded.
	check(t, s.Resize(MaxAxis, MaxAxis))
	if w, h := s.ui.Size(); w != MaxAxis || h != 2 {
		t.Fatal(w, h)
	}
	large := Options{Terminal: TerminalOptions{InlineRows: MaxCells/MaxAxis + 1}}
	if _, err := NewTestScreen(app, MaxAxis, MaxAxis, large); err != ErrSize {
		t.Fatal(err)
	}
}

func TestInlineScreenTickAndCancel(t *testing.T) {
	app := new(screenProbe)
	s, err := NewTestScreen(app, 5, 8, Options{Terminal: TerminalOptions{InlineRows: 1}, TickInterval: time.Second})
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	wantGrid(t, s, "海1  ")
	check(t, s.Resize(5, 12))
	wantStep(t, s, time.Millisecond, true, true)
	wantGrid(t, s, "海1  ")
	wantStep(t, s, time.Second-time.Millisecond, true, true)
	wantGrid(t, s, "海2  ")
	check(t, s.Feed([]byte("\x03")))
	wantStep(t, s, time.Hour, false, false)
	if !s.Finished() || app.ticks != 2 || app.draws != 3 {
		t.Fatal(app)
	}
}

func TestInlineIgnoresWindowMouseReports(t *testing.T) {
	app := new(screenProbe)
	s, err := NewTestScreen(app, 10, 8, Options{Terminal: TerminalOptions{InlineRows: 2}})
	check(t, err)
	defer s.Close()
	click := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 1}
	for i, height := range []int{8, 6, 1, 2} {
		check(t, s.Resize(10, height))
		wantStep(t, s, 0, true, true)
		action, err := s.Dispatch(click)
		check(t, err)
		if action != Ignore {
			t.Fatalf("dispatch in %d rows: %v", height, action)
		}
		action, err = s.DispatchMouse(click, MousePixels{})
		check(t, err)
		if action != Ignore {
			t.Fatalf("dispatch mouse in %d rows: %v", height, action)
		}
		check(t, s.Feed([]byte("\x1b[<0;2;1M\x1b[<0;2;1m")))
		wantStep(t, s, 0, false, false)
		check(t, s.Feed([]byte("\r")))
		if len(app.events) != i+1 || app.events[i].Kind != Key || app.events[i].Code != Enter {
			t.Fatalf("input in %d rows: %+v", height, app.events)
		}
	}
}
