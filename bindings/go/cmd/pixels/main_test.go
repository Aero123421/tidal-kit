//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package main

import (
	"bytes"
	"image/png"
	"strings"
	"testing"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func TestChartImageProtocol(t *testing.T) {
	var c chart
	for name, want := range map[string]tidal.ImageProtocol{
		"auto": tidal.ImagesAuto, "cells": tidal.ImagesCells,
		"kitty": tidal.ImagesKitty, "sixel": tidal.ImagesSixel,
	} {
		if app, err := c.configureImages(name); err != nil || app != &c || c.ImageProtocol() != want {
			t.Fatalf("--images=%s: got %d, %v, want %d", name, c.ImageProtocol(), err, want)
		}
	}
	app, err := c.configureImages("sixel:12x24")
	if err != nil {
		t.Fatal(err)
	}
	w, h := app.(interface{ SixelCell() (int, int) }).SixelCell()
	if w != 12 || h != 24 || c.ImageProtocol() != tidal.ImagesSixel {
		t.Fatal(w, h, c.ImageProtocol())
	}
	for _, name := range []string{"unknown", "kitty:12x24", "sixel:", "sixel:0x2", "sixel:-1x2",
		"sixel:257x1", "sixel:1x257", "sixel:12", "sixel:12x24x1", "sixel:12x24!"} {
		if _, err := c.configureImages(name); err == nil {
			t.Fatalf("accepted --images=%s", name)
		}
	}
}

func TestTideChart(t *testing.T) {
	var c chart
	defer c.close()
	var text, file bytes.Buffer
	if err := c.snapshot(&text); err != nil {
		t.Fatal(err)
	}
	if !bytes.Contains(text.Bytes(), []byte("Simulated tide     00:00")) || bytes.Contains(text.Bytes(), []byte{27}) || text.Len() != rows*(columns+1) {
		t.Fatalf("snapshot %q", text.String())
	}
	if err := c.paintExport(); err != nil {
		t.Fatal(err)
	}
	if err := writePNG(c.p, &file); err != nil {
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
	c := chart{hour: 9, images: tidal.ImagesAuto, mono: true}
	defer c.close()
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
		if size.h == 1 && c.p != nil {
			t.Fatal("allocated a hidden chart")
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

func TestChartResizesAndReusesRaster(t *testing.T) {
	c := chart{hour: 9}
	defer c.close()
	s, err := tidal.New(57, 16)
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if err := c.Draw(s); err != nil {
		t.Fatal(err)
	}
	if w, h := c.p.Size(); w != 228 || h != 112 {
		t.Fatal("unexpected 57×16 pane", w, h)
	}
	original := c.p
	for _, r := range []tidal.Rect{{Width: 57, Height: 14}, {Width: 30, Height: 6}, {Width: 1, Height: 1}, {Width: 80, Height: 1000}} {
		size, ok, err := s.MeasureImage(r)
		if err != nil || !ok {
			t.Fatal(r, ok, err)
		}
		if err := c.drawPane(s, r); err != nil {
			t.Fatal(err)
		}
		if w, h := c.p.Size(); c.p != original || w != size.RasterWidth || h != size.RasterHeight {
			t.Fatal(r, w, h, size)
		}
	}
}

func TestPaneMarkerFits(t *testing.T) {
	for _, size := range [][2]int{{120, 72}, {228, 112}, {456, 224}, {684, 210}, {456, 532}, {2048, 512}} {
		w, h := size[0], size[1]
		style := paneStyle(w, h)
		if style.grid < 1 || style.cursor < style.grid || style.radius < style.cursor {
			t.Fatal(size, style)
		}
		for hour := 0; hour < 24; hour++ {
			x := hourX(hour, w)
			y := style.baseline - style.perMeter*float32(tide(float64(hour)))
			if x < style.radius || x+style.radius > float32(w) || y < style.radius || y+style.radius > float32(h) {
				t.Fatalf("%dx%d: clipped marker at hour %d", w, h, hour)
			}
		}
	}
}

func BenchmarkChartPane(b *testing.B) {
	var c chart
	defer c.close()
	s, err := tidal.New(57, 16)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	pane := tidal.Rect{Y: 1, Width: 57, Height: 14}
	if err := c.drawPane(s, pane); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		c.hour = i % 24
		if err := c.drawPane(s, pane); err != nil {
			b.Fatal(err)
		}
	}
}
