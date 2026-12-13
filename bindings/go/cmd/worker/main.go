// Command worker hashes a redirected regular file after Enter. The UI stays
// on the controlling terminal and only the completed SHA-256 digest goes to stdout.
package main

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"os"
	"os/signal"
	"runtime"
	"syscall"
	"time"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

const usage = "usage: worker < file  |  worker --snapshot"

type report struct {
	bytes int64
	sum   []byte
	err   error
}

// One buffered report and one coalescing notification. The producer can
// skip intermediate progress but must deliver its result unless cancelled.
type inbox struct {
	reports chan report
	wake    chan struct{}
}

func (box inbox) send(ctx context.Context, r report) {
	if r.sum != nil || r.err != nil {
		select {
		case box.reports <- r:
		case <-ctx.Done():
			return
		}
	} else {
		select {
		case box.reports <- r:
		default:
			return
		}
	}
	select {
	case box.wake <- struct{}{}:
	default:
	}
}

func hash(ctx context.Context, src io.Reader, box inbox, done chan<- struct{}) {
	defer close(done)
	h := sha256.New()
	buf := make([]byte, 256<<10)
	var total int64
	var last time.Time
	for ctx.Err() == nil {
		n, err := src.Read(buf)
		h.Write(buf[:n])
		total += int64(n)
		switch err {
		case io.EOF:
			box.send(ctx, report{sum: h.Sum(nil)})
			return
		case nil:
			// Fast disks can deliver thousands of chunks per second.
			if time.Since(last) >= 50*time.Millisecond {
				box.send(ctx, report{bytes: total})
				last = time.Now()
			}
		default:
			box.send(ctx, report{err: err})
			return
		}
	}
}

type app struct {
	ctx     context.Context
	src     io.Reader
	box     inbox
	done    chan struct{}
	current report
}

func newApp(ctx context.Context, src io.Reader) *app {
	return &app{ctx: ctx, src: src, box: inbox{reports: make(chan report, 1), wake: make(chan struct{}, 1)}}
}

func (a *app) Event(e ui.Event) ui.Action {
	if e.Kind == ui.Key && e.Mods == 0 {
		switch e.Code {
		case ui.Escape:
			return ui.Quit
		case ui.Enter:
			if a.done == nil {
				a.done = make(chan struct{})
				go hash(a.ctx, a.src, a.box, a.done)
				return ui.Redraw
			}
		}
	}
	return ui.Ignore
}

func (a *app) Wake() ui.Action {
	select {
	case a.current = <-a.box.reports:
		if a.current.sum != nil || a.current.err != nil {
			return ui.Quit
		}
		return ui.Redraw
	default:
		return ui.Ignore
	}
}

func (a *app) Draw(s *ui.Surface) error {
	t := ui.DefaultTheme()
	if err := s.Clear(t.BG); err != nil {
		return err
	}
	text := "Ready   Enter hash   Esc cancel"
	if a.done != nil {
		text = fmt.Sprintf("SHA-256   %d MiB   Esc cancel", a.current.bytes>>20)
	}
	return s.Label(s.Area(), text, ui.AlignLeft, t)
}

func run(ctx context.Context, src io.Reader, snapshot bool) (string, error) {
	ctx, cancel := context.WithCancel(ctx)
	a := newApp(ctx, src)
	defer func() {
		cancel()
		if a.done != nil {
			<-a.done
		}
	}()
	opts := ui.Options{
		Wake:     a.box.wake,
		Terminal: ui.TerminalOptions{ControllingTTY: true},
	}
	if snapshot || runtime.GOOS != "windows" {
		opts.Terminal.InlineRows = 1
	}
	if snapshot {
		screen, err := ui.NewTestScreen(a, 60, 24, opts)
		if err != nil {
			return "", err
		}
		defer screen.Close()
		if _, _, err := screen.Step(0); err != nil {
			return "", err
		}
		return screen.Snapshot()
	}
	if err := ui.RunContext(ctx, a, opts); err != nil {
		return "", err
	}
	if a.current.sum == nil {
		return "", a.current.err
	}
	return fmt.Sprintf("%x\n", a.current.sum), nil
}

func command(args []string) (string, error) {
	if len(args) == 1 && args[0] == "--help" {
		return usage + `
Redirect a regular file into stdin. Press Enter to start SHA-256.
Use Ctrl+C for prompt cancellation. Esc also cancels, but on Linux and macOS
the app may print a completed digest before it recognizes a lone Esc.
`, nil
	}
	if len(args) == 1 && args[0] == "--snapshot" {
		return run(context.Background(), nil, true)
	}
	if len(args) != 0 {
		return "", errors.New(usage)
	}
	info, err := os.Stdin.Stat()
	if err != nil || !info.Mode().IsRegular() {
		return "", errors.New("redirect a regular file to stdin")
	}
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM, syscall.SIGHUP)
	defer stop()
	return run(ctx, os.Stdin, false)
}

func main() {
	text, err := command(os.Args[1:])
	if err == nil {
		_, err = fmt.Print(text)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "worker:", err)
		os.Exit(1)
	}
}
