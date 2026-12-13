//go:build cgo && linux

package tidal

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"os"
	"os/exec"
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
	ioctl(syscall.TIOCSWINSZ, unsafe.Pointer(&[4]uint16{10, 20, 160, 160}))
	slave, err := os.OpenFile(fmt.Sprintf("/dev/pts/%d", number), os.O_RDWR|syscall.O_NOCTTY, 0)
	check(t, err)
	defer slave.Close()
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestMousePTY$", "--", "--mouse-pty", mode)
	cmd.Stdin, cmd.Stdout, cmd.Stderr = slave, slave, slave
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
	stage := 0
	for {
		n, err := master.Read(buf)
		if err != nil {
			break
		}
		transcript.Write(buf[:n])
		out := transcript.String()
		switch {
		case stage == 0 && mode == "remote" && strings.Contains(out, "\x1b[?1003h"):
			_, err = master.WriteString("\x1b[<35;3;5M")
			stage = 2
		case stage == 0 && strings.Contains(out, "\x1b[?1016$p"):
			_, err = master.WriteString("\x1b[?1016;2$y")
			stage = 1
		case stage == 1 && strings.Contains(out, "\x1b[?1016h\x1b[?1016$p"):
			packet := "\x1b[<35;19;68M"
			if mode == "one" {
				packet = "\x1b[<35;20;69M"
			}
			_, err = master.WriteString("\x1b[?1016;1$y" + packet)
			stage = 2
		}
		if err != nil {
			break
		}
	}
	err = cmd.Wait()
	out := transcript.String()
	if err != nil || stage != 2 || !strings.Contains(out, "\x1b[?1003l") ||
		(mode == "remote" && strings.Contains(out, "\x1b[?1016")) ||
		(mode != "remote" && !strings.Contains(out, "\x1b[?1016l")) {
		t.Fatalf("session %v, stage %d: %q", err, stage, out)
	}
}
