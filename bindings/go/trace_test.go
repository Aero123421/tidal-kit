//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"fmt"
	"math"
	"sync"
	"testing"
)

func ExampleSurface_Trace() {
	s, err := New(32, 4)
	if err != nil {
		panic(err)
	}
	defer s.Close()
	values := []float32{3, 1, 4, 1, 5}
	var brush Brush
	_, err = s.Trace(Rect{Width: 32, Height: 4}, values, TraceOptions{Brush: &brush})
	if err != nil {
		panic(err)
	}
	for _, e := range []Event{{Kind: Key, Code: End}, {Kind: Key, Code: Left, Mods: Shift}} {
		if _, err := brush.Handle(e); err != nil {
			panic(err)
		}
	}
	if first, end, ok := brush.Range(); ok && !brush.Dragging() {
		fmt.Println(values[first:end])
	}
	// Output: [1 5]
}

func TestTraceGeometry(t *testing.T) {
	s := surface(t)
	values := make([]float32, 16)
	values[15] = 7
	p, err := s.Trace(Rect{36, 6, 9, 4}, values, TraceOptions{})
	check(t, err)
	if p != (TracePlot{Rect{36, 6, 4, 2}, 16, TraceExtent{0, 7}, true}) {
		t.Fatal(p)
	}
	values[15] = 42
	check(t, s.Close())
	for i := 0; i < 4; i++ {
		if first, end, ok := p.At(36+i, 7); !ok || first != 4*i || end != first+4 {
			t.Fatal(i, first, end, ok)
		}
		if band, ok := p.Band(4*i + 3); !ok || band != (Rect{36 + i, 6, 1, 2}) {
			t.Fatal(i, band, ok)
		}
	}
	if first, end, ok := p.DotAt(73, 24); !ok || first != 2 || end != 4 {
		t.Fatal(first, end, ok)
	}
	if r, ok := p.Selection(7, 10); !ok || r != (Rect{37, 6, 2, 2}) {
		t.Fatal(r, ok)
	}
	if x, y, ok := p.Dot(15, 7); !ok || x != 79 || y != 24 {
		t.Fatal(x, y, ok)
	}
	if v, ok := p.ValueAtDot(31); !ok || v != 0 {
		t.Fatal(v, ok)
	}
	if v, ok := p.ValueAt(6); !ok || v != 5.5 {
		t.Fatal(v, ok)
	}
	if _, _, ok := p.Dot(15, values[15]); ok {
		t.Fatal("projected out-of-range value")
	}
	if _, _, ok := p.At(40, 6); ok {
		t.Fatal("hit beyond clip")
	}
	if _, ok := p.Band(16); ok {
		t.Fatal("band beyond count")
	}
	if _, ok := p.ValueAtDot(23); ok {
		t.Fatal("readout above plot")
	}
}

func TestTraceGapsAndStyles(t *testing.T) {
	s := surface(t)
	area := Rect{1, 2, 9, 1}
	nan, inf := float32(math.NaN()), float32(math.Inf(1))
	values := []float32{1, nan, inf, -inf, 1}
	p, err := s.Trace(area, values, TraceOptions{Highlight: &SampleRange{2, 3}})
	check(t, err)
	if !p.HasExtent || p.Extent != (TraceExtent{1, 1}) {
		t.Fatal(p)
	}
	if _, y, ok := p.Dot(0, 1); !ok || y != 9 {
		t.Fatal(y, ok)
	}
	for i := 0; i < 9; i++ {
		c, ok, err := s.CellAt(i+1, 2)
		check(t, err)
		want := Style{FG: 0x69e1e5, BG: 0x0b0e18}
		if first, _, _ := p.At(i+1, 2); first == 2 {
			want.Attrs = Reverse
		}
		if !ok || c.Style != want || (c.Text() == " ") != (i > 0 && i < 8) {
			t.Fatalf("column %d: %+v", i, c)
		}
	}
	for _, data := range [][]float32{values[1:4], nil} {
		p, err := s.Trace(area, data, TraceOptions{})
		check(t, err)
		if _, ok := p.ValueAt(2); ok || p.HasExtent {
			t.Fatal(p)
		}
		if _, _, ok := p.At(1, 2); ok != (len(data) > 0) {
			t.Fatal(p, ok)
		}
	}
	var b Brush
	check(t, b.Sync(area, len(values)))
	check(t, b.Set(0, 1))
	style := Style{FG: 12, Attrs: Italic}
	selected := Style{FG: 3, BG: 4, Attrs: Bold}
	opts := TraceOptions{Style: &style, Selected: &selected, Highlight: &SampleRange{4, 5}, Brush: &b, Extent: &TraceExtent{2, 3}}
	p, err = s.Trace(area, values, opts)
	check(t, err)
	if !p.HasExtent || p.Extent != *opts.Extent {
		t.Fatal(p)
	}
	for x, want := range map[int]Style{1: selected, 9: style} {
		c, _, err := s.CellAt(x, 2)
		if err != nil || c.Text() != " " || c.Style != want {
			t.Fatal(x, c, err)
		}
	}
}

func expectBrush(t *testing.T, b *Brush, first, end, cursor int, dragging bool) {
	t.Helper()
	f, e, ok := b.Range()
	c, has := b.Cursor()
	if !ok || !has || f != first || e != end || c != cursor || b.Dragging() != dragging {
		t.Fatalf("got [%d,%d), cursor %d, dragging %t", f, e, c, b.Dragging())
	}
}

func TestBrushDragAndResize(t *testing.T) {
	s := surface(t)
	area := Rect{3, 1, 10, 2}
	values := make([]float32, 100)
	var b Brush
	opts := TraceOptions{Brush: &b}
	draw := func(r Rect) {
		t.Helper()
		_, err := s.Trace(r, values, opts)
		check(t, err)
	}
	handle := func(e Event, want BrushResult, pixels ...MousePixels) {
		t.Helper()
		got, err := b.Handle(e, pixels...)
		if err != nil || got != want {
			t.Fatal(e, got, err)
		}
	}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 5, Y: 2}
	handle(press, BrushIgnored)
	draw(area)
	check(t, b.Set(7, 9))
	handle(press, BrushPreview)
	expectBrush(t, &b, 20, 30, 29, true)
	draw(area)
	expectBrush(t, &b, 20, 30, 29, true)
	copy := b
	if copy.Cancel() != BrushCancelled || copy.Cancel() != BrushIgnored {
		t.Fatal("cancel")
	}
	expectBrush(t, &copy, 7, 9, 8, false)
	handle(Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 8, Y: 5}, BrushPreview)
	expectBrush(t, &b, 20, 60, 59, true)
	handle(Event{Kind: Mouse, Button: MouseLeft, Action: Release, X: 0, Y: 5}, BrushChanged)
	expectBrush(t, &b, 0, 30, 0, false)
	handle(Event{Kind: Key, Code: Right}, BrushChanged)
	handle(Event{Kind: Key, Code: Left, Mods: Shift}, BrushChanged)
	expectBrush(t, &b, 28, 30, 28, false)
	for _, e := range []Event{{Kind: Key, Code: Escape}, {Kind: Focus}} {
		handle(press, BrushPreview)
		handle(e, BrushCancelled)
		expectBrush(t, &b, 28, 30, 28, false)
	}
	handle(press, BrushPreview, MousePixels{46, 35, 8, 16})
	expectBrush(t, &b, 25, 30, 29, true)
	handle(Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 5, Y: 2}, BrushCancelled, MousePixels{51, 35, 10, 16})
	expectBrush(t, &b, 28, 30, 28, false)
	handle(press, BrushPreview, MousePixels{40, 35, 8, 16})
	expectBrush(t, &b, 20, 25, 24, true)
	draw(Rect{3, 1, 9, 2})
	expectBrush(t, &b, 28, 30, 28, false)
	check(t, b.Sync(area, 6))
	expectBrush(t, &b, 5, 6, 5, false)
	check(t, b.Set(1, 99))
	expectBrush(t, &b, 1, 6, 5, false)
	check(t, b.Set(0, 0))
	if _, _, ok := b.Range(); ok {
		t.Fatal("still selected")
	}
}

func TestTraceErrors(t *testing.T) {
	s := surface(t)
	area := Rect{0, 0, 4, 2}
	var b Brush
	check(t, b.Sync(area, 8))
	check(t, b.Set(1, 3))
	before := b
	_, err := s.Text(0, 0, "keep", Style{})
	check(t, err)
	if b.Sync(area, MaxTraceSamples+1) != ErrRange || b.Set(-1, 1) != ErrRange || b.Set(2, 1) != ErrRange {
		t.Fatal("accepted invalid geometry")
	}
	e := Event{Kind: Mouse, Action: Press, Button: MouseLeft, X: 1, Y: 1}
	for _, samples := range [][]MousePixels{{{16, 16, 8, 16}}, {{8, 16, 0, 16}}, {{}, {}}} {
		if _, err := b.Handle(e, samples...); err != ErrRange {
			t.Fatal(samples, err)
		}
	}
	for _, opts := range []TraceOptions{
		{Extent: &TraceExtent{0, float32(math.Inf(1))}, Brush: &b},
		{Extent: &TraceExtent{1, 0}, Brush: &b},
		{Highlight: &SampleRange{2, 1}},
		{Highlight: &SampleRange{2, 1}, Brush: &b},
		{Highlight: &SampleRange{-1, 2}, Brush: &b},
		{Style: &Style{FG: 1 << 24}},
		{Selected: &Style{Attrs: 64}},
	} {
		if _, err := s.Trace(area, nil, opts); err != ErrRange {
			t.Fatal(opts, err)
		}
	}
	if c, ok, err := s.CellAt(0, 0); err != nil || !ok || c.Text() != "k" || b != before {
		t.Fatal("invalid options changed the surface or brush", c, b, err)
	}
	if _, err := s.Trace(area, make([]float32, MaxTraceSamples+1), TraceOptions{Brush: &b}); err != ErrRange {
		t.Fatal(err)
	}
	check(t, s.Close())
	if _, err := s.Trace(area, nil, TraceOptions{Brush: &b}); err != ErrClosed || b != before {
		t.Fatal(err, b)
	}
}

func TestTraceIndependentCopies(t *testing.T) {
	s := surface(t)
	area := Rect{0, 0, 4, 2}
	values := []float32{1, 2, 3}
	var b Brush
	check(t, b.Sync(area, len(values)))
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func(local Brush) {
			defer wg.Done()
			for j := 0; j < 10; j++ {
				if _, err := local.Handle(Event{Kind: Key, Code: Right}); err != nil {
					t.Error(err)
				}
				if _, err := s.Trace(area, values, TraceOptions{Brush: &local}); err != nil {
					t.Error(err)
				}
			}
		}(b)
	}
	wg.Wait()
	if _, ok := b.Cursor(); ok {
		t.Fatal("copies shared selection")
	}
}

func BenchmarkTrace(b *testing.B) {
	s, err := New(80, 6)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	values := make([]float32, MaxTraceSamples)
	for i := range values {
		values[i] = float32(i % 64)
	}
	var brush Brush
	opts := TraceOptions{Brush: &brush}
	area := Rect{Width: 80, Height: 6}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		p, err := s.Trace(area, values, opts)
		if err != nil {
			b.Fatal(err)
		}
		_, _, _ = p.DotAt(1, 1)
		_, _ = brush.Handle(Event{Kind: Key, Code: Right})
	}
}

func TestBrushSetDirectional(t *testing.T) {
	var b Brush
	check(t, b.Sync(Rect{Width: 10, Height: 1}, 10))
	check(t, b.SetDirectional(3, 7, true))
	expectBrush(t, &b, 3, 7, 3, false)
	if got, err := b.Handle(Event{Kind: Key, Code: Left, Mods: Shift}); err != nil || got != BrushChanged {
		t.Fatal(got, err)
	}
	expectBrush(t, &b, 2, 7, 2, false)
	if b.SetDirectional(8, 2, false) != ErrRange {
		t.Fatal("reversed bounds accepted")
	}
	expectBrush(t, &b, 2, 7, 2, false)
	check(t, b.SetDirectional(3, 17, false))
	expectBrush(t, &b, 3, 10, 9, false)
	check(t, b.SetDirectional(0, 0, true))
	if _, ok := b.Cursor(); ok {
		t.Fatal("still selected")
	}
}
