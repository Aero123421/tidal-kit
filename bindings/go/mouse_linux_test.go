//go:build cgo && linux

package tidal

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"reflect"
	"strings"
	"syscall"
	"testing"
	"time"
	"unsafe"
)

// Exercise the native session in a subprocess so the test runner's stdio
// and terminal settings are never changed.
func TestMousePTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--mouse-pty" {
		mode := os.Args[len(os.Args)-1]
		p := &mouseProbe{action: Quit}
		p.options = MouseOptions{Hover: true, Pixels: MousePixelsAuto}
		want := MousePixels{19, 68, 8, 16}
		if mode == "remote" {
			want = MousePixels{}
			check(t, Run(p, Options{Mouse: true}))
		} else {
			if mode == "one" {
				p.options.Pixels = MousePixelsOne
			}
			ctx, cancel := context.WithTimeout(context.Background(), 4*time.Second)
			defer cancel()
			check(t, RunContext(ctx, p, Options{Mouse: true}))
		}
		e := Event{Kind: Mouse, Button: MouseNone, Action: Move, X: 2, Y: 4}
		if p.count != 1 || p.mouse != e || p.pixels != want || len(p.events) != 0 {
			t.Fatal(p)
		}
		return
	}
	for _, mode := range []string{"auto", "one", "remote"} {
		t.Run(mode, func(t *testing.T) { mousePTY(t, mode) })
	}
}

func mousePTY(t *testing.T, mode string) {
	stage := 0
	out := runPTY(t, "TestMousePTY", "--mouse-pty", mode, func(_ *os.Process, out string) string {
		switch {
		case stage == 0 && mode == "remote" && strings.Contains(out, "\x1b[?1003h"):
			stage = 2
			return "\x1b[<35;3;5M"
		case stage == 0 && strings.Contains(out, "\x1b[?1016$p"):
			stage = 1
			return "\x1b[?1016;2$y"
		case stage == 1 && strings.Contains(out, "\x1b[?1016h\x1b[?1016$p"):
			stage = 2
			packet := "\x1b[<35;19;68M"
			if mode == "one" {
				packet = "\x1b[<35;20;69M"
			}
			return "\x1b[?1016;1$y" + packet
		}
		return ""
	})
	if stage != 2 || !strings.Contains(out, "\x1b[?1003l") ||
		(mode == "remote" && strings.Contains(out, "\x1b[?1016")) ||
		(mode != "remote" && !strings.Contains(out, "\x1b[?1016l")) {
		t.Fatalf("stage %d: %q", stage, out)
	}
}

type ctrlCSession struct {
	ctrlCProbe
	cancel context.CancelFunc
}

func (p *ctrlCSession) Event(e Event) Action {
	p.screenProbe.Event(e)
	if e.Kind == Key {
		p.cancel()
	}
	return Ignore
}

func TestCtrlCPTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--ctrl-pty" {
		ctx, cancel := context.WithCancel(context.Background())
		defer cancel()
		p := &ctrlCSession{cancel: cancel}
		p.quit = os.Args[len(os.Args)-1] == "quit"
		want := []Event{{Kind: PasteBegin}, {Kind: PasteByte, Byte: 3}, {Kind: PasteEnd}}
		if p.quit {
			check(t, Run(p, Options{}))
		} else {
			if err := RunContext(ctx, p, Options{}); err != context.Canceled {
				t.Fatal(err)
			}
			want = append(want, Event{Kind: Key, Code: Char, Rune: 'c', Mods: Ctrl})
		}
		if p.calls != 1 || !reflect.DeepEqual(p.events, want) {
			t.Fatal(p.calls, p.events)
		}
		return
	}
	for _, mode := range []string{"quit", "handle"} {
		t.Run(mode, func(t *testing.T) {
			sent := false
			out := runPTY(t, "TestCtrlCPTY", "--ctrl-pty", mode, func(_ *os.Process, out string) string {
				if !sent && strings.Contains(out, "海0") {
					sent = true
					return "\x1b[200~\x03\x1b[201~\x03"
				}
				return ""
			})
			if !sent || !strings.Contains(out, "\x1b[?1049l") {
				t.Fatal(out)
			}
		})
	}
}

type stalledPasteProbe struct{ ctrlCProbe }

func (p *stalledPasteProbe) Event(e Event) Action {
	p.events = append(p.events, e)
	if e.Kind == PasteByte {
		return Quit
	}
	return Redraw
}

func (p *stalledPasteProbe) Draw(s *Surface) error {
	state := "ready"
	if len(p.events) != 0 {
		state = "pasting"
	}
	_, err := s.Text(0, 0, state, Style{})
	return err
}

func TestStalledPastePTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--paste-pty" {
		p := &stalledPasteProbe{} // QuitOnCtrlC returns false.
		want := []Event{{Kind: PasteBegin}}
		if os.Args[len(os.Args)-1] == "cli" {
			check(t, RunCLI(p, Options{}))
		} else {
			check(t, RunContext(context.Background(), p, Options{}))
			want = append(want, Event{Kind: PasteByte, Byte: 3})
		}
		if !reflect.DeepEqual(p.events, want) {
			t.Fatal(p.events)
		}
		return
	}
	for _, mode := range []string{"cli", "embedded"} {
		t.Run(mode, func(t *testing.T) {
			stage := 0
			out := runPTY(t, "TestStalledPastePTY", "--paste-pty", mode, func(_ *os.Process, out string) string {
				if stage == 0 && strings.Contains(out, "ready") {
					stage++
					return "\x1b[200~"
				}
				if stage == 1 && strings.Contains(out, "pasting") {
					stage++
					time.Sleep(650 * time.Millisecond)
					return "\x03"
				}
				return ""
			})
			if stage != 2 || !strings.Contains(out, "\x1b[?2004l") {
				t.Fatal(out)
			}
		})
	}
}

type imageSession struct {
	imageApp
	mode    string
	metrics ImageMetrics
}

func (p *imageSession) Event(e Event) Action {
	if e.Kind == Key {
		return Quit
	}
	return Ignore
}

func (p *imageSession) Draw(s *Surface) error {
	if p.mode == "mono" {
		if err := s.SetMode(Mono); err != nil {
			return err
		}
	}
	area := Rect{X: 1, Y: 1, Width: 5, Height: 3}
	if p.mode == "bottom" {
		area.Y = s.Area().Height - area.Height
	}
	m, _, err := s.MeasureImage(area)
	if err != nil {
		return err
	}
	p.metrics = m
	if err := s.DrawRGB(area, []byte{255, 255, 255}, 1, 1, ImageOptions{Fit: ImageStretch}); err != nil {
		return err
	}
	// Previewing a pending pane must still allow Kitty and Sixel output.
	if _, err := s.Snapshot(); err != nil {
		return err
	}
	if _, err := s.SnapshotSVG(SVGOptions{}); err != nil {
		return err
	}
	_, err = s.Text(0, 0, "ready", Style{})
	return err
}

type sizedImageSession struct {
	*imageSession
	w, h int
}

func (p sizedImageSession) SixelCell() (int, int) { return p.w, p.h }

func TestImageProtocolPTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--images-pty" {
		p := &imageSession{mode: os.Args[len(os.Args)-1]}
		p.protocol = ImagesSixel
		var app App = p
		want := ImageMetrics{40, 48, 40, 48, PaneMeasured}
		switch p.mode {
		case "auto":
			p.protocol = ImagesAuto
		case "mono", "bottom", "border":
			want = ImageMetrics{40, 48, 20, 24, PaneCells}
		case "override":
			app = sizedImageSession{p, 12, 24}
			want = ImageMetrics{60, 72, 60, 72, PaneMeasured}
		case "oversize":
			app = sizedImageSession{p, 256, 16}
			want = ImageMetrics{40, 48, 20, 24, PaneCells}
		}
		check(t, Run(app, Options{}))
		if p.calls != 1 || p.metrics != want {
			t.Fatal(p.calls, p.metrics)
		}
		return
	}
	// The PTY advertises Kitty. Explicit SIXEL must override auto detection.
	for _, mode := range []string{"sixel", "auto", "mono", "bottom", "border", "override", "oversize"} {
		t.Run(mode, func(t *testing.T) {
			sent := false
			out := runPTY(t, "TestImageProtocolPTY", "--images-pty", mode, func(_ *os.Process, out string) string {
				if !sent && strings.Contains(out, "ready") {
					sent = true
					return "q"
				}
				return ""
			})
			sixel := strings.Contains(out, "\x1bP")
			kitty := strings.Contains(out, "\x1b_G")
			if !sent || sixel != (mode == "sixel" || mode == "override") || kitty != (mode == "auto") ||
				mode == "sixel" && !strings.Contains(out, "q\"1;1;40;48") ||
				mode == "override" && !strings.Contains(out, "q\"1;1;60;72") {
				t.Fatalf("unexpected graphics protocol: %q", out)
			}
		})
	}
}

func TestLiveSizePTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--live-size-pty" {
		if w, h, ok := LiveSize(LiveStdout); ok || w != 0 || h != 0 {
			t.Fatal("stdout is a pipe", w, h, ok)
		}
		if w, h, ok := LiveSize(LiveStderr); !ok || w != 19 || h != 10 {
			t.Fatal("stderr should have one spare column", w, h, ok)
		}
		size := [4]uint16{1, 1}
		if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, os.Stderr.Fd(), syscall.TIOCSWINSZ, uintptr(unsafe.Pointer(&size))); errno != 0 {
			t.Fatal(errno)
		}
		if w, h, ok := LiveSize(LiveStderr); ok || w != 0 || h != 0 {
			t.Fatal("no usable columns after resize", w, h, ok)
		}
		return
	}
	if _, _, ok := LiveSize(0); ok {
		t.Fatal("invalid stream")
	}
	out := runPTY(t, "TestLiveSizePTY", "--live-size-pty", "stderr", func(*os.Process, string) string { return "" })
	if out != "" {
		t.Fatalf("size query wrote to stderr: %q", out)
	}
}

func runPTY(t *testing.T, name, tag, mode string, respond func(*os.Process, string) string) string {
	t.Helper()
	master, err := os.OpenFile("/dev/ptmx", os.O_RDWR|syscall.O_NOCTTY, 0)
	if err != nil {
		t.Skipf("PTY unavailable: %v", err)
	}
	defer master.Close()
	ioctl := func(op uintptr, p unsafe.Pointer) {
		t.Helper()
		if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, master.Fd(), op, uintptr(p)); errno != 0 {
			t.Fatal(errno)
		}
	}
	var unlock, number uint32
	ioctl(syscall.TIOCSPTLCK, unsafe.Pointer(&unlock))
	ioctl(syscall.TIOCGPTN, unsafe.Pointer(&number))
	size := [4]uint16{10, 20, 160, 160}
	if tag == "--images-pty" {
		switch mode {
		case "border", "override":
			// 12×24 cells plus a two-pixel border on each side.
			size = [4]uint16{10, 20, 244, 244}
		case "oversize":
			// 256 columns at 256 pixels each exceed the grid limit.
			size = [4]uint16{10, 256, 0, 0}
		}
	}
	ioctl(syscall.TIOCSWINSZ, unsafe.Pointer(&size))
	slave, err := os.OpenFile(fmt.Sprintf("/dev/pts/%d", number), os.O_RDWR|syscall.O_NOCTTY, 0)
	check(t, err)
	defer slave.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^"+name+"$", "--", tag, mode)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true, Setctty: true}
	var piped bytes.Buffer
	if tag == "--live-size-pty" {
		cmd.Stdin, cmd.Stdout, cmd.SysProcAttr = strings.NewReader("input"), &piped, nil
	}
	cmd.Env = []string{"LD_LIBRARY_PATH=" + os.Getenv("LD_LIBRARY_PATH"), "TERM=xterm-kitty", "KITTY_WINDOW_ID=1", "GORACE=atexit_sleep_ms=0"}
	if mode == "remote" {
		cmd.Env = append(cmd.Env, "SSH_TTY=/dev/pts/1")
	}
	if err := cmd.Start(); errors.Is(err, syscall.ENOEXEC) {
		t.Skip("cannot re-execute foreign test binary")
	} else {
		check(t, err)
	}
	check(t, slave.Close())

	var transcript bytes.Buffer
	buf := make([]byte, 4096)
	for {
		n, err := master.Read(buf)
		if err != nil {
			break
		}
		transcript.Write(buf[:n])
		if packet := respond(cmd.Process, transcript.String()); packet != "" {
			if _, err := master.WriteString(packet); err != nil {
				break
			}
		}
	}
	if err := cmd.Wait(); err != nil {
		t.Fatalf("session %v: %q", err, transcript.String()+piped.String())
	}
	return transcript.String()
}
