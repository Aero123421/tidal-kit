//go:build cgo && linux

package tidal

import (
	"os"
	"strings"
	"testing"
)

type liveFrameProbe struct{ frameProbe }

func (p *liveFrameProbe) Draw(ui *Surface) error {
	if err := p.frameProbe.Draw(ui); err != nil {
		return err
	}
	p.rates = nil
	if len(p.frames) > 1 || p.frames[0].ReducedMotion {
		_, err := ui.Text(0, 0, "ready", Style{})
		return err
	}
	return nil
}

func TestMotionPTY(t *testing.T) {
	if len(os.Args) >= 2 && os.Args[len(os.Args)-2] == "--motion-pty" {
		reduced := os.Args[len(os.Args)-1] == "reduced"
		if reduced {
			t.Setenv("TIDAL_REDUCED_MOTION", "yes")
		}
		p := new(liveFrameProbe)
		p.rates = []int{60}
		check(t, Run(p, Options{}))
		first := p.frames[0]
		if first.ReducedMotion != reduced || !first.Focused || (reduced && len(p.frames) != 1) ||
			(!reduced && (len(p.frames) != 2 || p.frames[1].Seconds <= first.Seconds)) {
			t.Fatal(p.frames)
		}
		return
	}
	for _, mode := range []string{"animate", "reduced"} {
		t.Run(mode, func(t *testing.T) {
			sent := false
			runPTY(t, "TestMotionPTY", "--motion-pty", mode, func(_ *os.Process, out string) string {
				if !sent && strings.Contains(out, "ready") {
					sent = true
					return "q"
				}
				return ""
			})
			if !sent {
				t.Fatal("missing frame")
			}
		})
	}
}
