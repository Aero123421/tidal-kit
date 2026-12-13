//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import "testing"

type hoverProbe struct {
	screenProbe
	options MouseOptions
	reads   int
}

func (p *hoverProbe) MouseOptions() MouseOptions {
	p.reads++
	return p.options
}

type mouseProbe struct {
	hoverProbe
	mouse  Event
	pixels MousePixels
	count  int
	action Action
}

func (p *mouseProbe) MouseEvent(e Event, sample MousePixels) Action {
	p.mouse, p.pixels = e, sample
	p.count++
	return p.action
}

func TestHoverWithOrdinaryEvent(t *testing.T) {
	p := &hoverProbe{options: MouseOptions{Hover: true}}
	s, err := NewTestScreen(p, 20, 10, Options{Mouse: true})
	check(t, err)
	defer s.Close()
	check(t, s.Feed([]byte("\x1b[<35;3;5M")))
	want := Event{Kind: Mouse, Button: MouseNone, Action: Move, X: 2, Y: 4}
	if p.reads != 1 || len(p.events) != 1 || p.events[0] != want {
		t.Fatal(p)
	}
	if _, err := s.DispatchMouse(want, MousePixels{19, 68, 8, 16}); err != ErrRange {
		t.Fatal(err)
	}
}

func TestMousePixels(t *testing.T) {
	for _, mode := range []MousePixelMode{MousePixelsAuto, MousePixelsZero, MousePixelsOne} {
		p := &mouseProbe{action: Redraw}
		p.options = MouseOptions{Hover: true, Pixels: mode}
		s, err := NewTestScreen(p, 20, 10, Options{Mouse: true})
		check(t, err)
		wantStep(t, s, 0, true, true)
		e := Event{Kind: Mouse, Button: MouseNone, Action: Move, X: 2, Y: 4}
		sample := MousePixels{19, 68, 8, 16}
		for _, bad := range []MousePixels{{19, 68, 0, 16}, {19, 68, 8, -1}, {-1, 68, 8, 16}, {24, 68, 8, 16}, {19, 63, 8, 16}} {
			if a, err := s.DispatchMouse(e, bad); a != Ignore || err != ErrRange {
				t.Fatal(bad, a, err)
			}
		}
		if _, err := s.DispatchMouse(Event{Kind: Key}, MousePixels{}); err != ErrRange {
			t.Fatal(err)
		}
		if a, err := s.DispatchMouse(e, sample); a != Redraw || err != nil || p.count != 1 || p.mouse != e || p.pixels != sample {
			t.Fatal(a, err, p)
		}
		if x, y := p.mouse.MousePosition(p.pixels); !p.pixels.Available() || x != 2.4375 || y != 4.28125 {
			t.Fatal(x, y, p)
		}
		wantStep(t, s, 0, true, false)
		check(t, s.Feed([]byte("\x1b[<35;3;5Mx")))
		if p.reads != 1 || p.count != 2 || p.mouse != e || p.pixels.Available() || len(p.events) != 1 || p.events[0].Rune != 'x' {
			t.Fatal(p)
		}
		p.action = Quit
		outside := Event{Kind: Mouse, Action: Release, X: 20, Y: 4}
		if a, err := s.Dispatch(outside); a != Quit || err != nil || !s.Finished() {
			t.Fatal(a, err)
		}
		if x, y := p.mouse.MousePosition(p.pixels); x != 20.5 || y != 4.5 {
			t.Fatal(x, y, p)
		}
		check(t, s.Close())
		if a, err := s.DispatchMouse(e, sample); a != Quit || err != ErrClosed {
			t.Fatal(a, err)
		}
	}
}

func TestDispatchMouseNativeLimits(t *testing.T) {
	p := &mouseProbe{action: Redraw}
	p.options = MouseOptions{Pixels: MousePixelsAuto}
	s, err := NewTestScreen(p, 4097, 2, Options{Mouse: true})
	check(t, err)
	defer s.Close()
	for _, bad := range []MousePixels{{65536, 0, 16, 8}, {0, 65536, 8, 16}, {0, 0, 65536, 8}, {0, 0, 8, 65536}} {
		// These samples do name the correct cell, but cannot be represented.
		e := Event{Kind: Mouse, X: bad.X / bad.CellWidth, Y: bad.Y / bad.CellHeight}
		if a, err := s.DispatchMouse(e, bad); a != Ignore || err != ErrRange || p.count != 0 {
			t.Fatal(bad, a, err, p.count)
		}
	}
	sample := MousePixels{65535, 65535, 65535, 65535}
	if a, err := s.DispatchMouse(Event{Kind: Mouse, X: 1, Y: 1}, sample); a != Redraw || err != nil || p.pixels != sample {
		t.Fatal(a, err, p.pixels)
	}
}

func TestInvalidMouseOptions(t *testing.T) {
	enabled := Options{Mouse: true}
	for _, tc := range []struct {
		app  App
		opts Options
	}{
		{&hoverProbe{options: MouseOptions{Hover: true}}, Options{}},
		{&hoverProbe{options: MouseOptions{Pixels: MousePixelsAuto}}, enabled},
		{&mouseProbe{hoverProbe: hoverProbe{options: MouseOptions{Pixels: MousePixelsOne | MousePixelsZero}}}, enabled},
		{&mouseProbe{hoverProbe: hoverProbe{options: MouseOptions{Pixels: MousePixelsAuto}}}, Options{}},
	} {
		if err := Run(tc.app, tc.opts); err != ErrRange {
			t.Fatal(err)
		}
		if _, err := NewTestScreen(tc.app, 20, 10, tc.opts); err != ErrRange {
			t.Fatal(err)
		}
	}
}
