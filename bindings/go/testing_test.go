//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"errors"
	"fmt"
	"math"
	"reflect"
	"strings"
	"testing"
	"time"
)

type screenProbe struct {
	ticks, draws int
	events       []Event
	fail         error
	quitTick     bool
}

func (p *screenProbe) Tick() Action {
	p.ticks++
	if p.quitTick {
		return Quit
	}
	return Redraw
}

func (p *screenProbe) Event(e Event) Action {
	p.events = append(p.events, e)
	switch {
	case e.Kind == PasteByte && e.Byte == '!':
		return Quit
	case e.Kind == Focus || e.Kind == PasteEnd:
		return Ignore
	case e.Kind == Key && e.Rune == '?':
		return Action(99)
	}
	return Redraw
}

func (p *screenProbe) Draw(ui *Surface) error {
	p.draws++
	if p.fail != nil {
		return p.fail
	}
	if err := ui.Clear(0); err != nil {
		return err
	}
	_, err := ui.Text(0, 0, fmt.Sprintf("海%d", p.ticks), Style{})
	return err
}

func newProbe(t *testing.T, p *screenProbe, interval time.Duration) *TestScreen {
	t.Helper()
	s, err := NewTestScreen(p, 5, 1, Options{TickInterval: interval})
	check(t, err)
	t.Cleanup(func() { check(t, s.Close()) })
	return s
}

func wantStep(t *testing.T, s *TestScreen, elapsed time.Duration, draw, changes bool) {
	t.Helper()
	n, drew, err := s.Step(elapsed)
	check(t, err)
	if drew != draw || (n > 0) != changes {
		t.Fatalf("step(%v) drew=%t bytes=%d, want draw=%t changes=%t", elapsed, drew, n, draw, changes)
	}
}

func wantGrid(t *testing.T, s *TestScreen, want string) {
	t.Helper()
	got, err := s.Snapshot()
	check(t, err)
	if got != want {
		t.Fatalf("grid %q, want %q", got, want)
	}
}

type repaintProbe struct{ fill Command }

func (p *repaintProbe) Event(Event) Action { return Ignore }
func (p *repaintProbe) Tick() Action       { p.fill.Ch ^= 1; return Redraw }
func (p *repaintProbe) Draw(s *Surface) error {
	return s.Batch([]Command{p.fill})
}

func BenchmarkScreenRepaint(b *testing.B) {
	p := &repaintProbe{fill: Command{Op: OpFill, Width: 160, Height: 48, Ch: 'X'}}
	s, err := NewTestScreen(p, 160, 48, Options{TickInterval: time.Millisecond})
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	if _, _, err := s.Step(0); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if n, drew, err := s.Step(time.Millisecond); err != nil || !drew || n < 160*48 {
			b.Fatal(n, drew, err)
		}
	}
}

func TestScreenSnapshotSVG(t *testing.T) {
	p := new(screenProbe)
	s := newProbe(t, p, 0)
	before, err := s.SnapshotSVG(SVGOptions{})
	check(t, err)
	if p.draws != 0 || strings.Contains(before, "海") {
		t.Fatal("snapshot ran the pending draw")
	}
	wantStep(t, s, 0, true, true)
	after, err := s.SnapshotSVG(SVGOptions{})
	check(t, err)
	if !strings.Contains(after, "海") {
		t.Fatal(after)
	}
	wantStep(t, s, 0, false, false)
	check(t, s.Close())
	if _, err := s.SnapshotSVG(SVGOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestScreenClockFocusResize(t *testing.T) {
	p := new(screenProbe)
	s := newProbe(t, p, time.Nanosecond)
	wantStep(t, s, 0, true, true)
	wantGrid(t, s, "海1  ")
	if _, _, err := s.Step(-1); err != ErrRange {
		t.Fatal(err)
	}
	wantStep(t, s, time.Millisecond-1, false, false)
	wantStep(t, s, 1, true, true)
	wantStep(t, s, math.MaxInt64, true, true)
	wantStep(t, s, 0, false, false)
	if p.ticks != 3 {
		t.Fatal(p.ticks)
	}
	_, err := s.Dispatch(Event{Kind: Focus})
	check(t, err)
	wantStep(t, s, math.MaxInt64, true, false)
	wantStep(t, s, math.MaxInt64, false, false)
	_, err = s.Dispatch(Event{Kind: Focus, Focused: true})
	check(t, err)
	wantStep(t, s, 0, true, true)
	if err := s.Resize(0, 1); err != ErrSize {
		t.Fatal(err)
	}
	check(t, s.Resize(5, 1))
	wantStep(t, s, 0, false, false)
	wantGrid(t, s, "海4  ")
	check(t, s.Resize(3, 2))
	wantGrid(t, s, "   \n   ")
	wantStep(t, s, 0, true, true)
	wantGrid(t, s, "海4\n   ")
}

func TestScreenParserPasteAndShortcuts(t *testing.T) {
	p := new(screenProbe)
	s := newProbe(t, p, 0)
	wantStep(t, s, 0, true, true)
	check(t, s.Feed([]byte("\x1b[")))
	wantStep(t, s, math.MaxInt64, false, false)
	check(t, s.Feed([]byte("A\x1b")))
	if len(p.events) != 1 {
		t.Fatal(p.events)
	}
	check(t, s.Timeout())
	check(t, s.Paste([]byte{3, 255}))
	want := []Event{{Kind: Key, Code: Up}, {Kind: Key, Code: Escape}, {Kind: PasteBegin}, {Kind: PasteByte, Byte: 3}, {Kind: PasteByte, Byte: 255}, {Kind: PasteEnd}}
	if !reflect.DeepEqual(p.events, want) {
		t.Fatal(p.events)
	}
	wantStep(t, s, 0, true, false)
	// Gaining focus invalidates the baseline even if the grid stays identical.
	_, err := s.Dispatch(Event{Kind: Focus, Focused: true})
	check(t, err)
	wantStep(t, s, 0, true, true)
	a, err := s.Dispatch(Event{Kind: Key, Code: Char, Rune: 'c', Mods: Ctrl | Alt})
	check(t, err)
	if a != Redraw {
		t.Fatal(a)
	}
	check(t, s.Feed([]byte("\x03q")))
	a, err = s.Dispatch(Event{Kind: Key, Code: Enter})
	check(t, err)
	if !s.Finished() || a != Quit || len(p.events) != 8 || p.draws != 3 {
		t.Fatal(p)
	}
	wantStep(t, s, math.MaxInt64, false, false)
}

func TestScreenCallbackFailuresAndQuit(t *testing.T) {
	p := new(screenProbe)
	s := newProbe(t, p, 0)
	check(t, s.Paste([]byte("!more")))
	if !s.Finished() || len(p.events) != 2 {
		t.Fatal(p.events)
	}
	p.quitTick = true
	s = newProbe(t, p, 1)
	wantStep(t, s, 0, false, false)
	if !s.Finished() || p.draws != 0 {
		t.Fatal(p)
	}
	p.fail = errors.New("draw failed")
	s = newProbe(t, p, 0)
	if _, _, err := s.Step(0); err != p.fail || !s.Finished() {
		t.Fatal(err)
	}
	wantStep(t, s, 0, false, false)
	s = newProbe(t, p, 0)
	if err := s.Feed([]byte("?more")); err != ErrRange || !s.Finished() {
		t.Fatal(err)
	}
}

func TestScreenLifetimeAndValidation(t *testing.T) {
	if _, err := NewTestScreen(nil, 1, 1, Options{}); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := NewTestScreen(noopApp{}, 0, 1, Options{}); err != ErrSize {
		t.Fatal(err)
	}
	if _, err := NewTestScreen(noopApp{}, 1, 1, Options{TickInterval: 1}); err != ErrRange {
		t.Fatal(err)
	}
	for _, interval := range []time.Duration{-1, math.MaxInt64} {
		if _, err := NewTestScreen(new(screenProbe), 1, 1, Options{TickInterval: interval}); err != ErrRange {
			t.Fatal(err)
		}
	}
	s := newProbe(t, new(screenProbe), 0)
	alias := *s
	check(t, alias.Close())
	for _, closed := range []*TestScreen{nil, {}, s, &alias} {
		check(t, closed.Close())
		if _, _, err := closed.Step(0); err != ErrClosed || !closed.Finished() {
			t.Fatal(err)
		}
		if _, err := closed.Snapshot(); err != ErrClosed {
			t.Fatal(err)
		}
		for _, err := range []error{closed.Resize(1, 1), closed.Feed(nil), closed.Paste(nil), closed.Timeout()} {
			if err != ErrClosed {
				t.Fatal(err)
			}
		}
	}
}

type ctrlCProbe struct {
	screenProbe
	quit  bool
	calls int
}

func (p *ctrlCProbe) QuitOnCtrlC() bool {
	p.calls++
	return p.quit
}

func TestScreenCtrlCPolicy(t *testing.T) {
	for _, quit := range []bool{true, false} {
		p := &ctrlCProbe{quit: quit}
		s, err := NewTestScreen(p, 10, 2, Options{})
		check(t, err)
		defer s.Close()
		p.quit = !quit // Session policy is read once.
		check(t, s.Feed([]byte("\x1b[200~\x03\x1b[201~\x03")))
		key := Event{Kind: Key, Code: Char, Rune: 'c', Mods: Ctrl}
		want := []Event{{Kind: PasteBegin}, {Kind: PasteByte, Byte: 3}, {Kind: PasteEnd}}
		action, err := s.Dispatch(key)
		check(t, err)
		if !quit {
			want = append(want, key, key)
		}
		if !reflect.DeepEqual(p.events, want) || s.Finished() != quit || p.calls != 1 ||
			(quit && action != Quit) || (!quit && action != Redraw) {
			t.Fatal(quit, p, action)
		}
	}
}
