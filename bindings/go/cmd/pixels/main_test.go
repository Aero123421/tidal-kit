//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package main

import (
	"bytes"
	"image/png"
	"strings"
	"testing"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func TestTideChart(t *testing.T) {
	p, err := tidal.NewPixelSurface(width, height)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	c := chart{p: p}
	var text, file bytes.Buffer
	if err := c.snapshot(&text); err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(text.Bytes(), []byte("Simulated tide     00:00")) || bytes.Contains(text.Bytes(), []byte{27}) || text.Len() != rows*(columns+1) {
		t.Fatalf("snapshot %q", text.String())
	}
	if err := writePNG(p, &file); err != nil {
		t.Fatal(err)
	}
	img, err := png.Decode(&file)
	if err != nil || img.Bounds().Dx() != width || img.Bounds().Dy() != height {
		t.Fatal("PNG export", err)
	}
	if c.Event(tidal.Event{Kind: tidal.Key, Code: tidal.Left}) != tidal.Redraw || c.hour != 23 {
		t.Fatal("previous hour")
	}
	text.Reset()
	if err := c.snapshot(&text); err != nil || !bytes.Contains(text.Bytes(), []byte("Simulated tide     23:00")) {
		t.Fatal("redraw", err)
	}
	if c.Event(tidal.Event{Kind: tidal.Key, Code: tidal.Right}) != tidal.Redraw || c.hour != 0 {
		t.Fatal("next hour")
	}
	if c.Event(tidal.Event{Kind: tidal.Key, Code: tidal.Escape}) != tidal.Quit {
		t.Fatal("escape")
	}
}

func TestChartHeaderFits(t *testing.T) {
	c := chart{hour: 23}
	for _, h := range []int{1, 5, 6, 16} {
		for w := 1; w <= 80; w++ {
			header := c.header(w, h)
			if len(header) > h {
				t.Fatalf("%dx%d: too many rows %q", w, h, header)
			}
			for _, line := range header {
				if len(line) > w {
					t.Fatalf("%dx%d: clipped %q", w, h, line)
				}
			}
			if w >= 3 && !strings.Contains(strings.Join(header, " "), "Esc") {
				t.Fatalf("%dx%d: missing Esc %q", w, h, header)
			}
		}
	}
}

func TestChartPaneLayout(t *testing.T) {
	p, err := tidal.NewPixelSurface(width, height)
	if err != nil {
		t.Fatal(err)
	}
	defer p.Close()
	c := chart{p: p, hour: 9, images: tidal.ImagesAuto, mono: true}
	s, err := tidal.NewTestScreen(&c, 1, 1, tidal.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	for _, size := range []struct {
		w, h     int
		lastTick string
	}{
		{1, 1, ""}, {8, 2, ""}, {32, 5, ""}, {24, 6, "18:00"}, {30, 12, "18:00"},
		{40, 14, "18:00"}, {48, 6, "21:00"}, {57, 16, "21:00"}, {80, 15, "21:00"},
	} {
		if err := s.Resize(size.w, size.h); err != nil {
			t.Fatal(err)
		}
		if _, drew, err := s.Step(0); err != nil || !drew {
			t.Fatal(drew, err)
		}
		text, err := s.Snapshot()
		if err != nil {
			t.Fatal(err)
		}
		lines := strings.Split(text, "\n")
		if len(lines) != size.h || len(lines[0]) != size.w {
			t.Fatal(text)
		}
		if size.w >= 8 && !strings.Contains(text, "Esc quit") && !strings.Contains(text, "Esc  quit") {
			t.Fatalf("missing exit control at %d columns:\n%s", size.w, text)
		}
		if size.w >= 24 && (!strings.Contains(text, "09:00") || !strings.Contains(text, "0.68 m")) {
			t.Fatal(text)
		}
		if size.w >= 24 && size.h >= 6 && !strings.Contains(text, "Left/Right") {
			t.Fatal(text)
		}
		if size.lastTick != "" && !strings.HasSuffix(strings.TrimSpace(lines[size.h-1]), size.lastTick) {
			t.Fatal(text)
		}
		if size.lastTick == "" && strings.Contains(lines[size.h-1], "21:00") {
			t.Fatal(text)
		}
	}
}
