package main

import (
	"fmt"
	"math"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func must[T any](value T, err error) T {
	if err != nil {
		panic(err)
	}
	return value
}

func check(ok bool) {
	if !ok {
		panic("trace geometry mismatch")
	}
}

func main() {
	screen := must(ui.New(12, 6))
	defer screen.Close()
	nan, inf := float32(math.NaN()), float32(math.Inf(1))
	sparse := must(screen.Trace(ui.Rect{X: 1, Y: 1, Width: 9, Height: 2}, []float32{0, 7, nan, -1, 1}, ui.TraceOptions{
		Extent: &ui.TraceExtent{Min: 0, Max: 7}, Highlight: &ui.SampleRange{First: 2, End: 3},
	}))
	data := []float32{
		0, 1, 7, 2, nan, 4, 4, inf, 3, 6, 7, 3, 1, 2, -inf, 6,
		5, 4, 2, 0, 7, 4, 5, 2, 1, 1, 3, 6, 7, nan, 4, 0,
	}
	var b ui.Brush
	draw := func() ui.TracePlot {
		return must(screen.Trace(ui.Rect{X: 4, Y: 4, Width: 11, Height: 4}, data, ui.TraceOptions{Brush: &b}))
	}
	p := draw()
	check(p.Area.Width == 8 && p.Area.Height == 2 && p.Count == 32 && p.HasExtent && p.Extent.Min == 0 && p.Extent.Max == 7)
	v, ok := p.ValueAt(4)
	check(ok && v == 5.5)
	v, ok = p.ValueAtDot(16)
	check(ok && v == 7)
	gap, ok := sparse.Band(2)
	check(ok)
	x, y, ok := sparse.Dot(1, 7)
	check(ok)
	start, stop, ok := p.At(6, 4)
	check(ok)
	left, right, ok := p.DotAt(13, 16)
	check(ok)
	px, py, ok := p.Dot(10, data[10])
	check(ok)
	fmt.Printf("%d,%d,%d,%d,%d,%d,%d,%d,%d,%d\x00", gap.X, gap.Width, x, y, start, stop, left, right, px, py)

	mouse := func(kind ui.MouseAction, x, y int) ui.Event {
		return ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: kind, X: x, Y: y}
	}
	pixel := func(x, y int) ui.MousePixels { return ui.MousePixels{X: x, Y: y, CellWidth: 10, CellHeight: 16} }
	steps := []struct {
		event  ui.Event
		pixels ui.MousePixels
	}{
		{mouse(ui.Press, 6, 4), pixel(65, 64)},
		{mouse(ui.Move, 8, 2), pixel(80, 32)},
		{mouse(ui.Release, 4, 4), pixel(40, 64)},
		{ui.Event{Kind: ui.Key, Code: ui.End, Mods: ui.Shift}, ui.MousePixels{}},
		{mouse(ui.Press, 5, 4), ui.MousePixels{}},
		{ui.Event{Kind: ui.Key, Code: ui.Escape}, ui.MousePixels{}},
	}
	for _, step := range steps {
		effect := must(b.Handle(step.event, step.pixels))
		plot := draw()
		first, end, ok := b.Range()
		check(ok)
		cursor, ok := b.Cursor()
		check(ok)
		band, ok := plot.Selection(first, end)
		check(ok)
		drag := 0
		if b.Dragging() {
			drag = 1
		}
		fmt.Printf("%d,%d,%d,%d,%d,%d,%d\x00%s\x00%s\x00",
			effect, first, end, cursor, drag, band.X, band.Width, must(screen.Snapshot()), must(screen.Render()))
		draw()
		check(len(must(screen.Render())) == 0)
	}
}
