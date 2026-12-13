//go:build cgo && linux

package tidal

import (
	"context"
	"errors"
	"os"
	"testing"
)

type liveWakeProbe struct {
	wakeProbe
	cancel context.CancelFunc
}

func (p *liveWakeProbe) Draw(s *Surface) error {
	if p.cancel != nil {
		p.cancel()
		return ErrRender
	}
	return p.screenProbe.Draw(s)
}

func TestRunContextWakeAndStopPTY(t *testing.T) {
	if len(os.Args) < 2 || os.Args[len(os.Args)-2] != "--wake-pty" {
		runPTY(t, "TestRunContextWakeAndStopPTY", "--wake-pty", "wake", func(*os.Process, string) string { return "" })
		return
	}

	// Race the stop notification against returning from Draw. Each new
	// session must be independent even if the allocator reuses the handle.
	for i := 0; i < 12; i++ {
		ctx, cancel := context.WithCancel(context.Background())
		p := &liveWakeProbe{cancel: cancel}
		err := RunContext(ctx, p, Options{})
		cancel()
		if !errors.Is(err, context.Canceled) || !errors.Is(err, ErrRender) {
			t.Fatal(err)
		}
	}

	// A worker notification uses the same bridge but must not stop the app.
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	ready := make(chan struct{}, 1)
	ready <- struct{}{}
	p := &liveWakeProbe{}
	p.action = Quit
	check(t, RunContext(ctx, p, Options{Wake: ready}))
	if p.wakes != 1 {
		t.Fatalf("got %d wakes, want one", p.wakes)
	}
}
