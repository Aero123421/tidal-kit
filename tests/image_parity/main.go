package main

import (
	"encoding/binary"
	"io"
	"math"
	"os"

	t "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func emit(data []byte, err error) {
	check(err)
	_, err = os.Stdout.Write(data)
	check(err)
}

func pathScene() {
	path, err := t.NewVectorPath([]t.PathCommand{
		t.MoveTo(3, 3), t.LineTo(17, 3), t.QuadraticTo(23, 4, 19, 13),
		t.CubicTo(17, 18, 2, 19, 3, 3), t.ClosePath(),
		t.MoveTo(7, 7), t.LineTo(11, 7), t.LineTo(11, 10), t.LineTo(7, 10), t.ClosePath(),
	}, 0.125)
	check(err)
	defer path.Close()
	m := t.Transform{}.Scale(1.5, 1.25).Translate(4, 2)
	p, err := t.NewPixelSurface(48, 32)
	check(err)
	defer p.Close()
	check(p.Clear(0x172330))
	check(p.FillPath(path, m, t.EvenOdd, 0x64ced3, 178))
	check(p.StrokePath(path, m, 1.75, 0xffdf97, 211))
	b, ok, err := path.Bounds(m, 1.5)
	check(err)
	if !ok || b.MinY != 5 || !b.Contains(19, 5) {
		panic("stroke bounds")
	}
	n, ok, err := path.Nearest(m, 19, 2.75)
	check(err)
	if !ok || n.X != 19 || n.Y != 5.75 || n.Distance != 3 || n.T != 0.5 || n.Segment != 0 {
		panic("nearest segment")
	}
	flip := t.Transform{}.Scale(2, -4).Translate(8, 12)
	dx, dy, err := flip.Vector(3, 5)
	check(err)
	inv, err := flip.Inverse()
	check(err)
	sx, sy, err := inv.Point(14, -8)
	check(err)
	if dx != 6 || dy != -20 || sx != 3 || sy != 5 {
		panic("inverse transform")
	}
	hit := func(inside bool, err error) byte {
		check(err)
		if inside {
			return 1
		}
		return 0
	}
	w, h := p.Size()
	emit([]byte{byte(w), byte(h), hit(path.Contains(m, t.EvenOdd, 17, 12)),
		hit(path.Contains(m, t.NonZero, 17, 12)), hit(path.ContainsStroke(m, 1.75, 9, 6))}, nil)
	emit(p.RGB())

	dst, err := t.NewPixelSurface(50, 26)
	check(err)
	defer dst.Close()
	check(dst.Clear(0x03172f))
	view, err := t.NewImageViewport(w, h, 20, 20)
	check(err)
	pixel := func(x, y float64, wantX, wantY int, wantHit bool) {
		sx, sy, ok, err := view.PixelAt(x, y)
		check(err)
		if ok != wantHit || ok && (sx != wantX || sy != wantY) {
			panic("unexpected source pixel")
		}
	}
	pixel(2, 1, 0, 0, false)
	pixel(10, 10, 24, 16, true)
	check(dst.DrawView(p, view, 1, 2, t.SampleAuto, 255))
	check(view.ZoomAt(4, 10, 10))
	check(view.Drag(2.5, -1.25))
	check(view.Resize(22, 18))
	pixel(11, 9, 22, 16, true)
	check(dst.DrawView(p, view, 24, 1, t.SampleNearest, 221))
	check(dst.Clip(t.PixelRect{42, 15, 7, 9}, func() error {
		return dst.DrawView(p, view, 39, 13, t.SampleLinear, 197)
	}))
	emit(dst.RGB())

	stops := []t.GradientStop{
		{Offset: 0, Color: 0x123456, Alpha: 255},
		{Offset: 0.5, Color: 0xd34e73, Alpha: 192},
		{Offset: 0.5, Color: 0x34dda0, Alpha: 240},
		{Offset: 1, Color: 0xff0022, Alpha: 0},
	}
	linear, err := t.NewGradient(t.GradientLinear, t.GradientRepeat, 20, 14, 28, 14, stops)
	check(err)
	radial, err := t.NewGradient(t.GradientRadial, t.GradientReflect, 20, 14, 28, 14, stops)
	check(err)
	sweep, err := t.NewGradient(t.GradientSweep, t.GradientPad, 20, 14, 28, 14, stops)
	check(err)
	points := [][2]float32{{20, 14}, {24, 14}, {14, 14}, {20, 4}, {30, 14}}
	for _, paint := range []t.Gradient{linear, radial, sweep} {
		for _, xy := range points {
			c, a, err := paint.Sample(xy[0], xy[1])
			emit([]byte{byte(c >> 16), byte(c >> 8), byte(c), a}, err)
		}
	}
	check(p.Clear(0x0e1624))
	check(p.Clip(t.PixelRect{10, 3, 29, 19}, func() error {
		check(p.PaintRect(t.PixelRect{2, 4, 34, 23}, 7, linear, 205))
		check(p.FillGradient(path, m, t.NonZero, radial, 183))
		return p.StrokeGradient(path, m, 2.25, sweep, 229)
	}))
	arcs, err := t.NewVectorPath([]t.PathCommand{
		t.Arc(39, 23, 6, 6, 0, -math.Pi/2), t.LineTo(39, 23), t.ClosePath(),
		t.Arc(35, 27, 10, 3, 0.25, 4.25), t.ClosePath(),
	}, 0.125)
	check(err)
	defer arcs.Close()
	check(p.FillGradient(arcs, t.Transform{}, t.EvenOdd, sweep, 199))
	check(p.StrokePath(arcs, t.Transform{}, 1.25, 0xffda86, 231))
	emit(p.RGB())
	emit(p.EncodePNG())
}

func traceScene() {
	nan := float32(math.NaN())
	sparse := []float32{0, 7, nan, 4, float32(math.Inf(1)), -2, 9}
	dense := make([]float32, 97)
	for i := range dense {
		dense[i] = 1
		if i >= 32 && i < 58 {
			dense[i] = nan
		}
	}
	dense[6], dense[81], dense[96] = 7, 6, 0
	p, err := t.NewPixelSurface(36, 27)
	check(err)
	defer p.Close()
	check(p.Clear(0x07101f))
	area, extent := t.Rect{2, 1, 32, 11}, t.TraceExtent{0, 7}
	if _, err := p.Trace(area, sparse, extent, t.PixelTraceOptions{Thickness: 17}); err == nil {
		panic("invalid stroke accepted")
	}
	top, err := p.Trace(area, sparse, extent, t.PixelTraceOptions{Columns: 4, Color: 0x69e1e5})
	check(err)
	var bottom t.PixelTrace
	check(p.Clip(t.PixelRect{2, 15, 25, 11}, func() error {
		alpha := uint8(183)
		bottom, err = p.Trace(t.Rect{2, 15, 28, 11}, dense, extent,
			t.PixelTraceOptions{Columns: 4, Thickness: 2.25, Color: 0xe68047, Alpha: &alpha})
		return err
	}))
	var points []byte
	for lane, plot := range []t.PixelTrace{top, bottom} {
		for i, v := range [][]float32{sparse, dense}[lane] {
			if x, y, ok := plot.Point(i, v); ok {
				points = append(points, byte(4*x), byte(4*y))
			} else {
				points = append(points, 255, 255)
			}
		}
	}
	emit(points, nil)
	emit(p.RGB())
}

func atlasScene() {
	const label = "海g月"
	data, err := io.ReadAll(os.Stdin)
	check(err)
	p, err := t.NewPixelSurface(48, 54)
	check(err)
	defer p.Close()
	check(p.Clear(0))
	check(p.SetAtlas(data))
	for row, size := range []float32{16, 15, 16} {
		if row == 2 {
			check(p.ClearAtlas())
		}
		font := t.PixelFont{Size: size, Bold: true, Tracking: 0.375}
		m, err := p.Metrics(label, font)
		check(err)
		advance, err := p.Text(2, float32(row*18), label, font, 0xffffff, 255)
		check(err)
		if advance != m.Advance {
			panic("draw and measure disagree")
		}
		fields := []float32{m.Advance, m.Baseline, m.Left, m.Top, m.Right, m.Bottom}
		check(binary.Write(os.Stdout, binary.LittleEndian, fields))
		check(binary.Write(os.Stdout, binary.LittleEndian, []uint32{m.Fallback, m.Missing}))
	}
	emit(p.RGB())
}

func main() {
	pathScene()
	traceScene()
	atlasScene()
	p, err := t.NewPixelSurface(13, 7)
	check(err)
	defer p.Close()
	check(p.Gradient(t.PixelRect{0, 0, 13, 7}, 0, 0x123456, 0x341142, 255))
	check(p.Clip(t.PixelRect{2, 1, 9, 5}, func() error {
		check(p.Rect(t.PixelRect{0, 2, 8, 5}, 2, 0x20cf95, 170))
		return p.Line(1, 6, 10, 0, 1.5, 0xffcc66, 204)
	}))
	check(p.Circle(10, 4, 2, 0x759bff, 180))
	check(p.Pixel(12, 0, 0xff0099, 255))
	rgb, err := p.RGB()
	emit(rgb, err)

	area := t.Rect{2, 1, 12, 7}
	for _, fit := range []t.ImageFit{t.ImageContain, t.ImageStretch, t.ImageCover} {
		for i, mode := range []t.ImageMode{t.ImageQuadrants, t.ImageHalf, t.ImageMono, t.ImageQuadrants} {
			ui, err := t.New(10, 5)
			check(err)
			if i == 3 {
				check(ui.SetMode(t.Mono))
			}
			opts := t.ImageOptions{Fit: fit, Mode: mode, Background: 0x345678}
			check(p.DrawTo(ui, area, opts))
			text, err := ui.Snapshot()
			emit([]byte(text+"\x00"), err)
			emit(ui.Render())
			emit([]byte{0}, nil)
			check(ui.DrawRGB(area, rgb, 13, 7, opts))
			idle, err := ui.Render()
			check(err)
			if len(idle) != 0 {
				panic("unexpected redraw")
			}
			check(ui.Close())
		}
	}
}
