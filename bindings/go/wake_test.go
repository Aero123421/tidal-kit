//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"context"
	"errors"
	"testing"
	"time"
)

type wakeProbe struct {
	screenProbe
	wakes  int
	action Action
}

func (p *wakeProbe) Wake() Action {
	p.wakes++
	return p.action
}

func TestWakeManualAndUnfocused(t *testing.T) {
	ready := make(chan struct{}, 1)
	ready <- struct{}{}
	p := &wakeProbe{action: Redraw}
	s, err := NewTestScreen(p, 5, 8, Options{
		Wake: ready, TickInterval: time.Second,
		Terminal: TerminalOptions{InlineRows: 1},
	})
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	check(t, s.Feed([]byte("\x1b[O")))
	wantStep(t, s, time.Hour, true, false)
	if p.wakes != 0 || p.ticks != 1 {
		t.Fatal(p)
	}
	if a, err := s.Wake(); err != nil || a != Redraw {
		t.Fatal(a, err)
	}
	if len(ready) != 1 || p.wakes != 1 || p.draws != 2 {
		t.Fatal(p, len(ready))
	}
	wantStep(t, s, 0, true, false)
	p.action = Quit
	if a, err := s.Wake(); err != nil || a != Quit || !s.Finished() {
		t.Fatal(a, err)
	}
	if a, err := s.Wake(); err != nil || a != Quit || p.wakes != 2 {
		t.Fatal(a, err, p)
	}
	wantStep(t, s, time.Hour, false, false)
	check(t, s.Close())
	if a, err := s.Wake(); err != ErrClosed || a != Quit {
		t.Fatal(a, err)
	}
}

func TestWakeValidation(t *testing.T) {
	opts := Options{Wake: make(chan struct{})}
	if err := Run(noopApp{}, opts); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := NewTestScreen(noopApp{}, 1, 1, opts); err != ErrRange {
		t.Fatal(err)
	}
	if a, err := newProbe(t, new(screenProbe), 0).Wake(); err != nil || a != Ignore {
		t.Fatal(a, err)
	}
	p := &wakeProbe{action: Action(99)}
	s, err := NewTestScreen(p, 5, 1, Options{})
	check(t, err)
	defer s.Close()
	if a, err := s.Wake(); err != ErrRange || a != Quit || !s.Finished() || p.wakes != 1 {
		t.Fatal(a, err, p)
	}
}

func TestRunContextAlreadyCancelled(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	p := &wakeProbe{}
	if err := RunContext(ctx, p, Options{Wake: make(chan struct{})}); err != context.Canceled {
		t.Fatal(err)
	}
	expired, stop := context.WithDeadline(context.Background(), time.Unix(0, 0))
	defer stop()
	if err := RunContext(expired, p, Options{}); err != context.DeadlineExceeded {
		t.Fatal(err)
	}
	if p.ticks+p.wakes+p.draws+len(p.events) != 0 {
		t.Fatal(p)
	}
}

type cancellingDraw struct {
	cancel context.CancelFunc
	draws  int
}

func (a *cancellingDraw) Event(Event) Action { return Ignore }

func (a *cancellingDraw) Draw(s *Surface) error {
	a.draws++
	a.cancel()
	return s.Label(s.Area(), "obsolete", AlignLeft, DefaultTheme())
}

func TestCancelInsideDrawSkipsPresentation(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	app := &cancellingDraw{cancel: cancel}
	s := surface(t)
	// A nil session makes an attempted presentation return ErrTerminalIO.
	// The cancelled frame must never reach the native presenter.
	if err := s.drawAndPresent(ctx, app, nil); err != context.Canceled {
		t.Fatal(err)
	}
	if err := s.drawAndPresent(ctx, app, nil); err != context.Canceled {
		t.Fatal(err)
	}
	if app.draws != 1 {
		t.Fatal(app.draws)
	}
}

func TestPickContextPreflight(t *testing.T) {
	cancelled, cancel := context.WithCancel(context.Background())
	cancel()
	expired, stop := context.WithDeadline(context.Background(), time.Unix(0, 0))
	defer stop()
	for _, tc := range []struct {
		ctx  context.Context
		want error
	}{
		{nil, ErrRange}, {cancelled, context.Canceled}, {expired, context.DeadlineExceeded},
	} {
		if index, ok, err := PickContext(tc.ctx, []string{"valid"}, TerminalOptions{}); index != 0 || ok || err != tc.want {
			t.Fatal(index, ok, err)
		}
		if got, err := PickManyContext(tc.ctx, []string{"valid"}, TerminalOptions{}); got != nil || err != tc.want {
			t.Fatal(got, err)
		}
	}
	for _, labels := range [][]string{nil, {"a\x00b"}, {"\xff"}} {
		if _, ok, err := PickContext(context.Background(), labels, TerminalOptions{}); ok || err != ErrRange {
			t.Fatal(labels, ok, err)
		}
		if got, err := PickMany(labels); got != nil || err != ErrRange {
			t.Fatal(labels, got, err)
		}
	}
}

func TestSessionErrorKeepsCancellationAndIO(t *testing.T) {
	err := addSessionError(ErrTerminalIO, context.DeadlineExceeded)
	if !errors.Is(err, ErrTerminalIO) || !errors.Is(err, context.DeadlineExceeded) {
		t.Fatal(err)
	}
	if again := addSessionError(err, ErrTerminalIO); again != err {
		t.Fatalf("duplicate cleanup failure: %v", again)
	}
}
