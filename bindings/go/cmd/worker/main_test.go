package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"io"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func TestSnapshot(t *testing.T) {
	text, err := command([]string{"--snapshot"})
	if err != nil || len(text) != 60 || strings.TrimSpace(text) != "Ready   Enter hash   Esc cancel" {
		t.Fatal(text, err)
	}
}

func startWorker(t *testing.T, src io.Reader) (*app, *ui.TestScreen, context.CancelFunc) {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	t.Cleanup(cancel)
	a := newApp(ctx, src)
	screen, err := ui.NewTestScreen(a, 60, 10, ui.Options{Wake: a.box.wake, Terminal: ui.TerminalOptions{ControllingTTY: true, InlineRows: 1}})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		screen.Close()
		cancel()
		if a.done != nil {
			wait(t, a.done)
		}
	})
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if err := screen.Paste([]byte("\r")); err != nil || a.done != nil {
		t.Fatal(err)
	}
	if err := screen.Feed([]byte("\x1b[O\r")); err != nil {
		t.Fatal(err)
	}
	if action, err := screen.Dispatch(ui.Event{Kind: ui.Key, Code: ui.Enter}); err != nil || action != ui.Ignore {
		t.Fatal(action, err)
	}
	return a, screen, cancel
}

func wait(t *testing.T, ch <-chan struct{}) {
	t.Helper()
	select {
	case <-ch:
	case <-time.After(5 * time.Second):
		t.Fatal("worker stalled")
	}
}

func TestWakeWithoutFocus(t *testing.T) {
	for _, input := range []string{"", "abc", strings.Repeat("海", 400_000)} {
		a, screen, _ := startWorker(t, strings.NewReader(input))
		for !screen.Finished() {
			wait(t, a.box.wake)
			if _, err := screen.Wake(); err != nil {
				t.Fatal(err)
			}
			if _, _, err := screen.Step(0); err != nil {
				t.Fatal(err)
			}
		}
		sum := sha256.Sum256([]byte(input))
		if a.current.err != nil || !bytes.Equal(a.current.sum, sum[:]) {
			t.Fatal(a.current)
		}
	}
}

func TestReadFailure(t *testing.T) {
	fail := errors.New("read failed")
	a, screen, _ := startWorker(t, iotest.ErrReader(fail))
	wait(t, a.box.wake)
	if action, err := screen.Wake(); err != nil || action != ui.Quit || a.current.err != fail || a.current.sum != nil {
		t.Fatal(action, err, a.current)
	}
}

func TestCancelWithUndeliveredProgress(t *testing.T) {
	a, screen, cancel := startWorker(t, strings.NewReader("abc"))
	wait(t, a.box.wake) // Leave the report buffered, so completion cannot send.
	if action, err := screen.Dispatch(ui.Event{Kind: ui.Key, Code: ui.Escape}); err != nil || action != ui.Quit {
		t.Fatal(action, err)
	}
	cancel()
	wait(t, a.done)
	if a.current.sum != nil {
		t.Fatal("printed a partial digest")
	}
}
