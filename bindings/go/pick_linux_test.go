//go:build cgo && linux

package tidal

import (
	"context"
	"os"
	"os/signal"
	"reflect"
	"strings"
	"syscall"
	"testing"
	"time"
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
		term := TerminalOptions{}
		if strings.HasSuffix(mode, "signal") || strings.HasSuffix(mode, "cli") {
			term = TerminalOptions{ControllingTTY: true, InlineRows: 6}
		}
		defer func() {
			if modes() != before {
				t.Fatal("picker left terminal settings changed")
			}
		}()
		labels := []string{"first", "second"}
		switch mode {
		case "cli":
			if i, ok, err := PickCLI(labels, term); i != 0 || ok || err != nil {
				t.Fatal(i, ok, err)
			}
			return
		case "multi-cli":
			if got, err := PickManyCLI(labels, term); got != nil || err != nil {
				t.Fatal(got, err)
			}
			return
		}
		ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGTERM)
		defer stop()
		if strings.HasPrefix(mode, "multi") {
			var want []uint32
			var wantErr error
			switch mode {
			case "multi-signal":
				wantErr = context.Canceled
			case "multi-check":
				want = []uint32{0, 1}
			case "multi-current":
				want = []uint32{1}
			}
			got, err := PickManyContext(ctx, labels, term)
			if !reflect.DeepEqual(got, want) || err != wantErr {
				t.Fatal(got, err)
			}
			return
		}
		i, ok, err := PickContext(ctx, labels, term)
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
		"multi-signal": "", "multi-check": "\x1b[B\x1b[Z\t\r", "multi-current": "sec\r", "multi-escape": "\t\x1b",
		"cli": "xyz\x1b[200~partial", "multi-cli": "\txyz\x1b[200~partial",
	} {
		t.Run(mode, func(t *testing.T) {
			sent := false
			interrupt := strings.HasSuffix(mode, "cli")
			out := runPTY(t, "TestPickContextPTY", "--pick-pty", mode, func(proc *os.Process, out string) string {
				if interrupt && sent && strings.Contains(out, "xyz") {
					interrupt = false
					time.Sleep(650 * time.Millisecond)
					return "\x03"
				}
				if sent || !strings.Contains(out, "second") {
					return ""
				}
				sent = true
				if strings.HasSuffix(mode, "signal") {
					check(t, proc.Signal(syscall.SIGTERM))
				}
				return packet
			})
			if !sent || interrupt || !strings.Contains(out, "\x1b[?2004l") || !strings.Contains(out, "\x1b[?25h") {
				t.Fatal(out)
			}
		})
	}
}
