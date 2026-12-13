//go:build cgo && linux

package tidal

import (
	"context"
	"os"
	"os/signal"
	"strings"
	"syscall"
	"testing"
	"unsafe"
)

func TestPickContextPTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--pick-pty" {
		mode := os.Args[len(os.Args)-1]
		modes := func() syscall.Termios {
			t.Helper()
			var v syscall.Termios
			if _, _, errno := syscall.Syscall(syscall.SYS_IOCTL, os.Stdin.Fd(), syscall.TCGETS, uintptr(unsafe.Pointer(&v))); errno != 0 {
				t.Fatal(errno)
			}
			return v
		}
		before := modes()
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM)
		defer stop()
		term := TerminalOptions{}
		if mode == "signal" {
			term = TerminalOptions{ControllingTTY: true, InlineRows: 6}
		}
		i, ok, err := PickContext(ctx, []string{"first", "second"}, term)
		if modes() != before {
			t.Fatal("picker left terminal settings changed")
		}
		wantIndex, wantOK := 0, false
		var wantErr error
		switch mode {
		case "signal":
			wantErr = context.Canceled
		case "select":
			wantIndex, wantOK = 1, true
		}
		if i != wantIndex || ok != wantOK || err != wantErr {
			t.Fatal(i, ok, err)
		}
		return
	}
	for mode, packet := range map[string]string{
		"signal": "", "select": "\x1b[200~sec\r\n\x1b[201~\r", "escape": "\x1b", "ctrl-c": "\x03",
	} {
		t.Run(mode, func(t *testing.T) {
			sent := false
			out := runPTY(t, "TestPickContextPTY", "--pick-pty", mode, func(proc *os.Process, out string) string {
				if sent || !strings.Contains(out, "second") {
					return ""
				}
				sent = true
				if mode == "signal" {
					check(t, proc.Signal(syscall.SIGTERM))
				}
				return packet
			})
			if !sent || !strings.Contains(out, "\x1b[?2004l") || !strings.Contains(out, "\x1b[?25h") {
				t.Fatal(out)
			}
		})
	}
}
