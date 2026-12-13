//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"testing"
)

func TestPixelTraceClipAndGaps(t *testing.T) {
	s := pixels(t, 26, 9)
	const bg Color = 0x173352
	check(t, s.Clear(bg))
	values := []float32{0, 0, float32(math.NaN()), 0, 0}
	area := Rect{1, 2, 25, 5}
	var plot PixelTrace
	check(t, s.Clip(PixelRect{5, 0, 19, 9}, func() error {
		var err error
		plot, err = s.Trace(area, values, TraceExtent{0, 0}, PixelTraceOptions{})
		return err
	}))
	for x, want := range map[int]Color{4: bg, 6: 0, 13: bg, 20: 0, 24: bg} {
		if got, err := s.ColorAt(x, 4); err != nil || got != want {
			t.Fatal(x, got, want, err)
		}
	}
	values[0] = 7
	check(t, s.Close())
	if x, y, ok := plot.Point(0, 0); !ok || x != 1.5 || y != 4.5 {
		t.Fatal(x, y, ok)
	}
	if x, y, ok := plot.Point(4, 0); !ok || x != 25.5 || y != 4.5 {
		t.Fatal(x, y, ok)
	}
	for _, value := range []float32{7, values[2], float32(math.Inf(1))} {
		if _, _, ok := plot.Point(0, value); ok {
			t.Fatal(value)
		}
	}
	for _, index := range []int{-1, 5, math.MaxInt} {
		if _, _, ok := plot.Point(index, 0); ok {
			t.Fatal(index)
		}
	}
}

func TestPixelTraceCellAlignment(t *testing.T) {
	s := pixels(t, 25, 11)
	grid := surface(t)
	extent := TraceExtent{-10, 10}
	// Seven pixels per cell split into left/right dot widths of three/four.
	for _, count := range []int{1, 2, 3, 5, 8, 21, 57} {
		values := make([]float32, count)
		cells, err := grid.Trace(Rect{4, 1, 3, 2}, values, TraceOptions{Extent: &extent})
		check(t, err)
		plot, err := s.Trace(Rect{2, 1, 21, 9}, values, extent, PixelTraceOptions{Columns: cells.Area.Width, Color: 0x69e1e5})
		check(t, err)
		for i, v := range values {
			x, y, ok := plot.Point(i, v)
			if !ok || y != 5.5 {
				t.Fatal(i, x, y, ok)
			}
			local := int(x) - 2
			dot := 2 * (cells.Area.X + local/7)
			if local%7 >= 3 {
				dot++
			}
			first, end, hit := cells.DotAt(dot, 4)
			if !hit || i < first || i >= end {
				t.Fatalf("count %d index %d x %g dot %d hit [%d,%d)", count, i, x, dot, first, end)
			}
		}
	}
}

func TestPixelTraceStroke(t *testing.T) {
	s := pixels(t, 13, 7)
	area := Rect{2, 1, 9, 5}
	extent := TraceExtent{0, 1}
	values := []float32{0, 1}
	color := Color(0x80a0f0)
	p, err := s.Trace(area, values, extent, PixelTraceOptions{Color: color})
	check(t, err)
	if x, y, ok := p.Point(1, 1); !ok || x != 10.5 || y != 1.5 {
		t.Fatal(x, y, ok)
	}
	if x, y, ok := p.Point(0, 0); !ok || x != 2.5 || y != 5.5 {
		t.Fatal(x, y, ok)
	}
	if got, err := s.ColorAt(6, 3); err != nil || got != color {
		t.Fatal(got, err)
	}
	want, err := s.RGB()
	check(t, err)
	check(t, s.Clear(0))
	alpha := uint8(255)
	opts := PixelTraceOptions{Color: color, Thickness: 1.75, Alpha: &alpha}
	_, err = s.Trace(area, values, extent, opts)
	check(t, err)
	assertRGB(t, s, 13, 7, want)
	alpha = 0
	_, err = s.Trace(area, []float32{1, 0}, extent, opts)
	check(t, err)
	assertRGB(t, s, 13, 7, want)
}

func TestPixelTraceValidation(t *testing.T) {
	s := pixels(t, 9, 9)
	area := Rect{1, 1, 7, 7}
	extent := TraceExtent{0, 1}
	opts := PixelTraceOptions{Color: 0xffffff}
	values := []float32{0, 1}
	nan, inf := float32(math.NaN()), float32(math.Inf(1))
	empty, err := s.Trace(area, nil, extent, opts)
	check(t, err)
	if _, _, ok := empty.Point(0, 0); ok {
		t.Fatal("empty trace projected a point")
	}
	_, err = s.Trace(area, []float32{nan, inf, -inf}, extent, opts)
	check(t, err)
	for _, r := range []Rect{{-1, 1, 1, 1}, {0, 0, 1, 0}, {MaxAxis, 0, 1, 1}, {0, 2, 1, MaxAxis}, {0, 0, math.MaxInt, 1}} {
		if _, err := s.Trace(r, values, extent, opts); err != ErrRange {
			t.Fatal(r, err)
		}
	}
	for _, e := range []TraceExtent{{1, 0}, {nan, 1}, {0, inf}} {
		if _, err := s.Trace(area, values, e, opts); err != ErrRange {
			t.Fatal(e, err)
		}
	}
	for _, o := range []PixelTraceOptions{{Columns: -1}, {Columns: MaxAxis + 1}, {Color: 1 << 24}, {Thickness: -1}, {Thickness: 16.1}, {Thickness: nan}} {
		if _, err := s.Trace(area, values, extent, o); err != ErrRange {
			t.Fatal(o, err)
		}
	}
	if _, err := s.Trace(area, make([]float32, MaxTraceSamples+1), extent, opts); err != ErrRange {
		t.Fatal(err)
	}
	assertRGB(t, s, 9, 9, make([]byte, 9*9*3))
	check(t, s.Close())
	if _, err := s.Trace(area, values, extent, opts); err != ErrClosed {
		t.Fatal(err)
	}
}

func BenchmarkPixelTrace(b *testing.B) {
	s, err := NewPixelSurface(560, 96)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	values := make([]float32, MaxTraceSamples)
	for i := range values {
		values[i] = float32(i % 64)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		p, err := s.Trace(Rect{0, 0, 560, 96}, values, TraceExtent{0, 63}, PixelTraceOptions{Color: 0x69e1e5, Columns: 80})
		if err != nil {
			b.Fatal(err)
		}
		_, _, _ = p.Point(1, 1)
	}
}
