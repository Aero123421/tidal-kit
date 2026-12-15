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

type focusProbe struct {
	ctrlCProbe
	reads, wakes int
}

func (p *focusProbe) FocusedInput() bool { p.reads++; return true }
func (p *focusProbe) Wake() Action       { p.wakes++; return Redraw }

func TestScreenFocusedInput(t *testing.T) {
	plain := new(screenProbe)
	legacy := newProbe(t, plain, 0)
	check(t, legacy.Feed([]byte("\x1b[Ox")))
	if len(plain.events) != 2 || plain.events[1].Rune != 'x' {
		t.Fatal(plain.events)
	}

	for _, quit := range []bool{false, true} {
		p := &focusProbe{ctrlCProbe: ctrlCProbe{quit: quit}}
		s, err := NewTestScreen(p, 10, 2, Options{})
		check(t, err)
		defer s.Close()
		check(t, s.Feed([]byte("\x1b[Ox\x1b[<0;1;1M\x1b[200~!\x03\x1b[201~")))
		action, err := s.Wake()
		check(t, err)
		if action != Redraw || p.wakes != 1 {
			t.Fatal(action, p)
		}
		check(t, s.Feed([]byte("\x03")))
		if s.Finished() != quit || !reflect.DeepEqual(p.events, []Event{{Kind: Focus}}) || p.reads != 1 {
			t.Fatal(quit, p)
		}
		if !quit {
			check(t, s.Feed([]byte("\x1b[I\x03")))
			want := []Event{{Kind: Focus}, {Kind: Focus, Focused: true}, {Kind: Key, Code: Char, Rune: 'c', Mods: Ctrl}}
			if !reflect.DeepEqual(p.events, want) || p.reads != 1 {
				t.Fatal(p)
			}
		}
	}
}

func TestScreenFocusChangeRetiresSplitPasteAndSubmit(t *testing.T) {
	lost, back := Event{Kind: Focus}, Event{Kind: Focus, Focused: true}
	enter := Event{Kind: Key, Code: Enter}
	send := func(s *TestScreen, e Event) {
		t.Helper()
		_, err := s.Dispatch(e)
		check(t, err)
	}
	for _, splitOpener := range []bool{false, true} {
		p := new(focusProbe)
		s, err := NewTestScreen(p, 10, 2, Options{})
		check(t, err)
		if splitOpener {
			check(t, s.Feed([]byte("\x1b[200")))
			send(s, lost)
			send(s, back)
			check(t, s.Feed([]byte("~abc\x1b[201~\r\n")))
		} else {
			send(s, lost)
			check(t, s.Feed([]byte("\x1b[200~abc")))
			send(s, back)
			check(t, s.Feed([]byte("def\x1b[201~\r\n")))
		}
		if !reflect.DeepEqual(p.events, []Event{lost, back}) {
			t.Fatalf("split opener=%v: %+v", splitOpener, p.events)
		}
		check(t, s.Feed([]byte("\r")))
		if !reflect.DeepEqual(p.events, []Event{lost, back, enter}) {
			t.Fatal(p.events)
		}

		// A duplicate focus report leaves the opener intact.
		p.events = nil
		check(t, s.Feed([]byte("\x1b[200")))
		send(s, back)
		check(t, s.Feed([]byte("~x\x1b[201~\r")))
		want := []Event{back, {Kind: PasteBegin}, {Kind: PasteByte, Byte: 'x'}, {Kind: PasteEnd}, enter}
		if !reflect.DeepEqual(p.events, want) {
			t.Fatal(p.events)
		}
		check(t, s.Close())
	}

	// With the default policy even a paste begun while blurred reaches the app.
	p := new(screenProbe)
	s := newProbe(t, p, 0)
	send(s, lost)
	check(t, s.Feed([]byte("\x1b[200~a")))
	send(s, back)
	check(t, s.Feed([]byte("b\x1b[201~\r\n")))
	want := []Event{lost, {Kind: PasteBegin}, {Kind: PasteByte, Byte: 'a'}, back,
		{Kind: PasteByte, Byte: 'b'}, {Kind: PasteEnd}, enter, enter}
	if !reflect.DeepEqual(p.events, want) {
		t.Fatal(p.events)
	}
}

func TestScreenFocusCancelsGestures(t *testing.T) {
	p := new(focusProbe)
	s, err := NewTestScreen(p, 10, 2, Options{})
	check(t, err)
	defer s.Close()
	mouse := func(b MouseButton, a MouseAction) Event { return Event{Kind: Mouse, Button: b, Action: a} }
	press := mouse(MouseLeft, Press)
	drag := mouse(MouseLeft, Move)
	release := mouse(MouseLeft, Release)
	up := mouse(MouseNone, Release)
	hover := mouse(MouseNone, Move)
	wheel := mouse(WheelUp, Press)
	right := mouse(MouseRight, Press)
	begin := Event{Kind: PasteBegin}
	lost, back := Event{Kind: Focus}, Event{Kind: Focus, Focused: true}
	send := func(events ...Event) {
		t.Helper()
		for _, e := range events {
			_, err := s.Dispatch(e)
			check(t, err)
		}
	}
	send(press, begin, lost, right, begin, back)
	send(Event{Kind: PasteByte, Byte: '!'}, Event{Kind: PasteEnd}, drag, release, mouse(MouseRight, Release))
	if !reflect.DeepEqual(p.events, []Event{press, begin, lost, back}) {
		t.Fatal(p.events)
	}

	// Hover drops all buttons. A specific release drops only its own button.
	p.events = nil
	send(press, hover, release, wheel, press, right, drag, release, release, up, up, press)
	check(t, s.Resize(8, 1))
	_, err = s.DispatchMouse(release, MousePixels{})
	check(t, err)
	if !reflect.DeepEqual(p.events, []Event{press, hover, wheel, press, right, drag, release, up, press, release}) {
		t.Fatal(p.events)
	}

	// A focus sequence inside pasted text remains literal.
	p.events = nil
	check(t, s.Feed([]byte("\x1b[200~\x1b[O\x1b[201~")))
	want := []Event{begin, {Kind: PasteByte, Byte: 27}, {Kind: PasteByte, Byte: '['}, {Kind: PasteByte, Byte: 'O'}, {Kind: PasteEnd}}
	if !reflect.DeepEqual(p.events, want) {
		t.Fatal(p.events)
	}
}

func TestScreenSplitMouse(t *testing.T) {
	const press = "\x1b[<0;1;1M"
	const tail = "\x1b[<32;1;1M\x1b[<0;1;1m"
	for _, focused := range []bool{false, true} {
		for split := 1; split < len(press); split++ {
			p := new(focusProbe)
			var app App = p
			if !focused {
				app = &p.screenProbe
			}
			s, err := NewTestScreen(app, 80, 24, Options{Mouse: true})
			check(t, err)
			_, _, err = s.Step(0)
			check(t, err)
			check(t, s.Feed([]byte(press[:split])))
			check(t, s.Resize(40, 5))
			_, _, err = s.Step(0)
			check(t, err)
			check(t, s.Feed([]byte(press[split:]+tail+"!")))
			if !reflect.DeepEqual(p.events, []Event{{Kind: Key, Code: Char, Rune: '!'}}) {
				t.Fatalf("focused=%t split=%d stale click: %+v", focused, split, p.events)
			}
			check(t, s.Feed([]byte(press+tail)))
			if len(p.events) != 4 || p.events[1].Action != Press || p.events[2].Action != Move || p.events[3].Action != Release {
				t.Fatal(p.events)
			}
			check(t, s.Close())
		}
	}
}

func TestScreenSplitClickSubmit(t *testing.T) {
	const prefix = "\x1b[<0;1;1"
	enter := Event{Kind: Key, Code: Enter}
	for _, rows := range []int{0, 2} {
		app := new(focusProbe)
		s, err := NewTestScreen(app, 16, 4, Options{
			Mouse: rows == 0, Terminal: TerminalOptions{InlineRows: rows},
		})
		check(t, err)
		wantStep(t, s, 0, true, true)
		check(t, s.Feed([]byte(prefix)))
		check(t, s.Resize(14, 3))
		wantStep(t, s, 0, true, true)

		// Inline screens ignore all mouse reports, so the CRLF still belongs to the app.
		var want []Event
		for _, read := range []string{"M\r\n", prefix + "m\r\n"} {
			check(t, s.Feed([]byte(read)))
			if rows != 0 {
				want = append(want, enter, enter)
			}
			if !reflect.DeepEqual(app.events, want) {
				t.Fatalf("inline=%d after %q: %+v", rows, read, app.events)
			}
		}
		// A new read and a modified Enter are intentional, even after a stale click.
		check(t, s.Feed([]byte("\r")))
		check(t, s.Feed([]byte(prefix)))
		check(t, s.Resize(16, 4))
		check(t, s.Feed([]byte("M\x1b[13;5u")))
		want = append(want, enter, Event{Kind: Key, Code: Enter, Mods: Ctrl})
		if !reflect.DeepEqual(app.events, want) {
			t.Fatalf("inline=%d intentional keys: %+v", rows, app.events)
		}
		check(t, s.Close())
	}

	// A standalone Parser has no terminal read boundaries.
	var parser Parser
	var events []Event
	emit := func(e Event) { events = append(events, e) }
	parser.Feed([]byte(prefix), emit)
	parser.RetirePointer()
	parser.Feed([]byte("M\r\n"+prefix+"m\r\n"), emit)
	if !reflect.DeepEqual(events, []Event{enter, enter, enter, enter}) {
		t.Fatal(events)
	}
}

func TestScreenInterruptedMouse(t *testing.T) {
	p := new(focusProbe)
	s, err := NewTestScreen(p, 10, 3, Options{Mouse: true})
	check(t, err)
	defer s.Close()
	prefix := []byte("\x1b[<0;1;1")
	check(t, s.Feed(prefix))
	for _, focused := range []bool{false, true} {
		_, err := s.Dispatch(Event{Kind: Focus, Focused: focused})
		check(t, err)
	}
	check(t, s.Feed([]byte("M\x1b[<0;1;1m")))
	if len(p.events) != 2 {
		t.Fatal(p.events)
	}
	check(t, s.Feed(prefix))
	check(t, s.Resize(10, 3))
	check(t, s.Feed([]byte("M\x1b[<0;1;1")))
	check(t, s.Resize(8, 4))
	check(t, s.Feed([]byte("m")))
	if len(p.events) != 4 || p.events[2].Action != Press || p.events[3].Action != Release {
		t.Fatal(p.events)
	}
	// Resize must preserve an unrelated partial key and literal paste data.
	check(t, s.Feed([]byte("\x1b[")))
	check(t, s.Resize(6, 2))
	check(t, s.Feed([]byte("A\x1b[200~\x1b[<0;1;1")))
	check(t, s.Resize(7, 2))
	check(t, s.Feed([]byte("M\x1b[201~")))
	if len(p.events) < 7 || p.events[4].Code != Up || p.events[5].Kind != PasteBegin || p.events[len(p.events)-1].Kind != PasteEnd {
		t.Fatal(p.events)
	}
	var pasted []byte
	for _, e := range p.events[6 : len(p.events)-1] {
		if e.Kind != PasteByte {
			t.Fatal(e)
		}
		pasted = append(pasted, e.Byte)
	}
	if string(pasted) != "\x1b[<0;1;1M" {
		t.Fatal(pasted)
	}
	p.events = nil
	check(t, s.Feed(prefix))
	alias := *s
	check(t, s.Close())
	if err := alias.Feed([]byte("M")); err != ErrClosed || len(p.events) != 0 {
		t.Fatal(err, p.events)
	}
}

type readForm struct {
	t                 *testing.T
	router            *FocusRouter
	events            []Event
	text              []byte
	owners, confirmed []FocusID
}

func (p *readForm) FocusedInput() bool { return true }
func (p *readForm) Draw(s *Surface) error {
	w := s.Area().Width
	id := FocusID(1)
	if w < 60 {
		id = 2
	}
	_, err := p.router.Sync(s, []FocusRegion{
		{ID: id, Area: Rect{0, 0, w, 1}, Capture: true},
		{ID: 3, Area: Rect{0, 1, w, 1}},
	}, false)
	return err
}
func (p *readForm) Wake() Action {
	check(p.t, p.router.Invalidate())
	return Redraw
}
func (p *readForm) Event(e Event) Action {
	p.events = append(p.events, e)
	routed, err := p.router.Handle(e)
	check(p.t, err)
	if e.Kind == PasteByte {
		p.text = append(p.text, e.Byte)
		p.owners = append(p.owners, routed.Target)
	}
	id, err := p.router.Confirmed()
	check(p.t, err)
	if id != 0 {
		p.confirmed = append(p.confirmed, id)
	}
	return Ignore
}

func TestScreenReadTargets(t *testing.T) {
	router, err := NewFocusRouter(2)
	check(t, err)
	defer router.Close()
	p := &readForm{t: t, router: router}
	s, err := NewTestScreen(p, 80, 24, Options{Mouse: true})
	check(t, err)
	defer s.Close()
	step := func() { t.Helper(); _, _, err := s.Step(0); check(t, err) }
	feed := func(data string) { t.Helper(); check(t, s.Feed([]byte(data))) }
	confirmed := func(ids ...FocusID) {
		t.Helper()
		if !reflect.DeepEqual(p.confirmed, ids) {
			t.Fatalf("got confirmations %v, want %v", p.confirmed, ids)
		}
	}
	step()
	feed("\x1b[200")
	check(t, s.Resize(40, 5))
	step()
	feed("~OLD\x1b[201~\r")
	if len(p.events) != 0 {
		t.Fatal(p.events)
	}
	feed("\r") // A new read may submit.
	confirmed(2)

	// Wake retires the hit map even when the painted bounds are identical.
	feed("\x1b[<0;1;1")
	_, err = s.Wake()
	check(t, err)
	step()
	feed("M\x1b[<0;1;1m")
	if len(p.events) != 1 {
		t.Fatal(p.events)
	}
	feed("\x1b[<0;1;1")
	check(t, s.SetReducedMotion(true))
	step()
	feed("M\x1b[<0;1;1m")
	confirmed(2, 2)

	// Geometry alone changes. The keyboard owner survives the resize.
	feed("\x1b[200")
	check(t, s.Resize(48, 5))
	step()
	feed("~A\x1b[201~\r")
	confirmed(2, 2, 2)
	feed("\t\x1b[200~B\x1b[201~\r")
	if string(p.text) != "AB" || !reflect.DeepEqual(p.owners, []FocusID{2, 3}) {
		t.Fatal(p.text, p.owners)
	}
	confirmed(2, 2, 2, 3)
	// The opener belongs to the owner after Tab, even across reads.
	feed("\t\x1b[200")
	feed("~ok\x1b[201~\r")
	if string(p.text[2:]) != "ok" || !reflect.DeepEqual(p.owners[2:], []FocusID{2, 2}) {
		t.Fatal(p.text, p.owners)
	}
	confirmed(2, 2, 2, 3, 2)
}

func TestParseSnapshot(t *testing.T) {
	for _, tc := range []struct {
		args []string
		want *SnapshotSize
	}{
		{[]string{"--tsv"}, nil},
		{[]string{"--snapshot", "--tsv"}, &SnapshotSize{80, 12}},
		{[]string{"--tsv", "--snapshot", "1", "1"}, &SnapshotSize{1, 1}},
		{[]string{"--snapshot", "256", "128", "--tsv"}, &SnapshotSize{256, 128}},
	} {
		got, rest, err := ParseSnapshot(tc.args, 80, 12)
		if err != nil || !reflect.DeepEqual(got, tc.want) || !reflect.DeepEqual(rest, []string{"--tsv"}) {
			t.Fatalf("%q: size %v, remaining %q, err %v", tc.args, got, rest, err)
		}
	}
	for _, tail := range [][]string{
		{"--snapshot"}, {"1"}, {"1", "--tsv"}, {"1", "1", "--snapshot"},
		{"0", "1"}, {"1", "0"}, {"257", "1"}, {"1", "129"}, {"+1", "2"}, {"1", "2x"},
	} {
		if _, _, err := ParseSnapshot(append([]string{"--snapshot"}, tail...), 80, 12); err != ErrRange {
			t.Errorf("accepted --snapshot %q: %v", tail, err)
		}
	}
}
