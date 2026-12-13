//go:build tidal_pixels && cgo && (linux || darwin)

package main

import (
	"bytes"
	"image/png"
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
