//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"sync"
	"testing"
)

func TestLayerAcrossSurfaces(t *testing.T) {
	src := surface(t)
	style := Style{FG: 0xffcc00, BG: 0x223344, Attrs: Bold | Italic}
	_, err := src.Text(5, 3, "A海e\u0301!", style)
	check(t, err)
	check(t, src.SetTextCursor(5, 3))
	parent, err := src.View(Rect{2, 1, 9, 4})
	check(t, err)
	v, err := parent.Inset(1, 1)
	check(t, err)
	frame(t, src)
	layer, err := v.CaptureLayer(Rect{1, 0, 60, 90})
	check(t, err)
	defer layer.Close()
	if len(frame(t, src)) != 0 {
		t.Fatal("capture dirtied source")
	}
	check(t, src.Clear(0))
	check(t, src.Resize(5, 1))
	check(t, src.Resize(40, 8))
	if _, err := v.CaptureLayer(v.Area()); err != ErrClosed {
		t.Fatal(err)
	}
	if err := v.DrawLayer(Rect{}, layer, LayerOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
	if w, h := layer.Size(); w != 6 || h != 2 || layer.Source() != (Rect{4, 2, 6, 2}) {
		t.Fatal(layer.Source(), w, h)
	}
	check(t, src.DrawLayer(layer.Source(), layer, LayerOptions{}))
	if cell, ok, err := src.CellAt(6, 3); !ok || err != nil || cell.Text() != "海" || cell.Style != style {
		t.Fatal(cell, err)
	}
	check(t, src.Close())

	dst := surface(t)
	check(t, dst.Resize(10, 2))
	check(t, dst.Fill(0, 0, 10, 2, '#', Style{}))
	check(t, dst.SetTextCursor(3, 0))
	outer, err := dst.View(Rect{1, 0, 7, 1})
	check(t, err)
	child, err := outer.View(Rect{1, 0, 5, 4})
	check(t, err)
	draw := func() {
		check(t, child.DrawLayer(Rect{1, 0, 40, 8}, layer, LayerOptions{SourceX: 1, SourceY: 1}))
	}
	draw()
	got, err := dst.Snapshot()
	check(t, err)
	if got != "###A海e\u0301###\n##########" {
		t.Fatalf("nested crop %q", got)
	}
	if x, y, ok, err := dst.TextCursor(); x != 3 || y != 0 || !ok || err != nil {
		t.Fatal(x, y, ok, err)
	}
	frame(t, dst)
	draw()
	if len(frame(t, dst)) != 0 {
		t.Fatal("unchanged layer produced a diff")
	}
}

func TestLayerWideEdgesAndSpaces(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(8, 4))
	style := Style{FG: 0xabcdef, BG: 0x123456, Attrs: Underline}
	_, err := s.Text(0, 0, "海A  \u0301B波", style)
	check(t, err)
	full, err := s.CaptureLayer(Rect{0, 0, 8, 1})
	check(t, err)
	defer full.Close()
	split, err := s.CaptureLayer(Rect{1, 0, 6, 1})
	check(t, err)
	defer split.Close()
	check(t, s.Fill(0, 0, 8, 4, '.', Style{}))
	// Skip clipped halves whether the cut happens at capture or at draw.
	check(t, s.DrawLayer(Rect{1, 0, 6, 1}, split, LayerOptions{}))
	check(t, s.DrawLayer(Rect{1, 1, 6, 1}, full, LayerOptions{SourceX: 1}))
	check(t, s.DrawLayer(Rect{0, 2, 8, 1}, full, LayerOptions{SkipSpaces: true}))
	check(t, s.DrawLayer(Rect{0, 3, 8, 1}, full, LayerOptions{}))
	got, err := s.Snapshot()
	check(t, err)
	const want = "..A  \u0301B..\n..A  \u0301B..\n海A. \u0301B波\n海A  \u0301B波"
	if got != want {
		t.Fatalf("got %q, want %q", got, want)
	}
	for _, p := range []struct {
		x, y  int
		style Style
	}{{3, 2, Style{}}, {4, 2, style}, {3, 3, style}, {7, 3, style}} {
		if c, ok, err := s.CellAt(p.x, p.y); !ok || err != nil || c.Style != p.style {
			t.Fatal(p, c, err)
		}
	}
}

func TestLayerLimitsAndClose(t *testing.T) {
	s := surface(t)
	r := s.Area()
	layer, err := s.CaptureLayer(Rect{X: 40, Width: 5, Height: 3})
	check(t, err)
	if w, h := layer.Size(); w != 0 || h != 3 {
		t.Fatal(w, h)
	}
	frame(t, s)
	check(t, s.DrawLayer(r, layer, LayerOptions{}))
	pixels := []byte{255, 255, 255, 0, 0, 0}
	check(t, s.DrawRGB(Rect{0, 0, 1, 1}, pixels, 1, 2, ImageOptions{Mode: ImageHalf}))
	// The headless image fallback is ordinary cell content.
	cells, err := s.CaptureLayer(r)
	check(t, err)
	defer cells.Close()
	frame(t, s)
	check(t, s.DrawLayer(r, cells, LayerOptions{SourceX: math.MaxInt32}))
	check(t, s.DrawLayer(r, cells, LayerOptions{SourceY: 8}))
	check(t, s.DrawLayer(Rect{}, cells, LayerOptions{}))
	bad := Rect{X: -1}
	if capture, err := s.CaptureLayer(bad); err != ErrRange || capture != nil {
		t.Fatal(err)
	}
	for _, err := range []error{
		s.DrawLayer(bad, cells, LayerOptions{}),
		s.DrawLayer(r, cells, LayerOptions{SourceX: -1}),
		s.DrawLayer(r, cells, LayerOptions{SourceY: -1}),
	} {
		if err != ErrRange {
			t.Fatal(err)
		}
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("empty or invalid draw changed grid")
	}
	alias := *layer
	check(t, alias.Close())
	for _, v := range []*Layer{nil, {}, layer, &alias} {
		check(t, v.Close())
		if w, h := v.Size(); w != 0 || h != 0 || v.Source() != (Rect{}) {
			t.Fatal(w, h)
		}
		if err := s.DrawLayer(r, v, LayerOptions{}); err != ErrLayerClosed {
			t.Fatal(err)
		}
	}
	check(t, s.Close())
	if _, err := s.CaptureLayer(r); err != ErrClosed {
		t.Fatal(err)
	}
	if err := s.DrawLayer(r, cells, LayerOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestLayerConcurrentClose(t *testing.T) {
	src := surface(t)
	layer, err := src.CaptureLayer(src.Area())
	check(t, err)
	defer layer.Close()
	var wg sync.WaitGroup
	start := make(chan struct{})
	for i := 0; i < 4; i++ {
		dst := surface(t)
		alias := *layer
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer alias.Close()
			<-start
			for j := 0; j < 100; j++ {
				_, _ = alias.Size()
				err := dst.DrawLayer(dst.Area(), &alias, LayerOptions{})
				if err == ErrLayerClosed {
					return
				}
				if err != nil {
					t.Error(err)
					return
				}
			}
		}()
	}
	close(start)
	wg.Wait()
	if err := src.DrawLayer(src.Area(), layer, LayerOptions{}); err != ErrLayerClosed {
		t.Fatal(err)
	}
}

func BenchmarkDrawLayer(b *testing.B) {
	s, err := New(80, 24)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	area := s.Area()
	if err := s.Fill(0, 0, 80, 24, '海', Style{FG: 0xabcdef}); err != nil {
		b.Fatal(err)
	}
	layer, err := s.CaptureLayer(area)
	if err != nil {
		b.Fatal(err)
	}
	defer layer.Close()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := s.DrawLayer(area, layer, LayerOptions{}); err != nil {
			b.Fatal(err)
		}
	}
}
