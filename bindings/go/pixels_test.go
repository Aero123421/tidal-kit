//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"errors"
	"image"
	"image/color"
	"image/png"
	"math"
	"reflect"
	"strings"
	"sync"
	"testing"
)

func pixels(t *testing.T, w, h int) *PixelSurface {
	t.Helper()
	p, err := NewPixelSurface(w, h)
	check(t, err)
	t.Cleanup(func() { _ = p.Close() })
	return p
}

func assertRGB(t *testing.T, p *PixelSurface, w, h int, want []byte) {
	t.Helper()
	if x, y := p.Size(); x != w || y != h {
		t.Fatalf("size = %dx%d, want %dx%d", x, y, w, h)
	}
	got, err := p.RGB()
	check(t, err)
	if !bytes.Equal(got, want) {
		t.Fatalf("RGB = %x, want %x", got, want)
	}
}

func TestPixelSurfaceStorage(t *testing.T) {
	for _, size := range [][2]int{{0, 1}, {1, -2}, {8193, 1}, {4096, 2049}, {math.MaxInt, math.MaxInt}} {
		if _, err := NewPixelSurface(size[0], size[1]); err != ErrSize {
			t.Fatalf("%v: %v", size, err)
		}
	}
	p := pixels(t, 2, 1)
	alias := *p
	assertRGB(t, p, 2, 1, make([]byte, 6))
	src := []byte{1, 2, 3, 4, 5, 6}
	check(t, p.WriteRGB(src))
	if got, err := alias.ColorAt(1, 0); err != nil || got != 0x040506 {
		t.Fatal(got, err)
	}
	for _, point := range [][2]int{{-1, 0}, {2, 0}, {0, 1}, {0, math.MaxInt}} {
		if _, err := p.ColorAt(point[0], point[1]); err != ErrRange {
			t.Fatal(point, err)
		}
	}
	src[0] = 0
	snap, err := alias.RGB()
	check(t, err)
	snap[1] = 0
	dst := make([]byte, 6)
	check(t, p.CopyRGB(dst))
	if p.WriteRGB(src[:5]) != ErrRange || p.CopyRGB(make([]byte, 7)) != ErrRange || p.Resize(1, 8193) != ErrSize {
		t.Fatal("invalid size accepted")
	}
	check(t, alias.Resize(2, 1))
	want := []byte{1, 2, 3, 4, 5, 6}
	assertRGB(t, p, 2, 1, want)
	check(t, alias.Resize(1, 2))
	assertRGB(t, p, 1, 2, make([]byte, 6))
	if _, err := p.ColorAt(1, 0); err != ErrRange {
		t.Fatal(err)
	}
	check(t, alias.Close())
	for _, closed := range []*PixelSurface{p, &alias, {}, nil} {
		check(t, closed.Close())
		if _, err := closed.ColorAt(0, 0); err != ErrClosed {
			t.Fatal("read after close")
		}
		if w, h := closed.Size(); w != 0 || h != 0 {
			t.Fatal(w, h)
		}
		if _, err := closed.RGB(); err != ErrClosed || closed.Clear(0) != ErrClosed {
			t.Fatal("use after close")
		}
	}
	if !bytes.Equal(dst, want) || !bytes.Equal(snap, []byte{1, 0, 3, 4, 5, 6}) {
		t.Fatal("snapshot has native lifetime")
	}
}

func TestPixelClip(t *testing.T) {
	p := pixels(t, 3, 1)
	stop := errors.New("stop")
	err := p.Clip(PixelRect{0, 0, 2, 1}, func() error {
		if p.Resize(3, 1) != ErrRange || p.LoadPNG(nil, PNGOptions{}) != PNGInvalidOptions {
			t.Fatal("replacement inside clip")
		}
		check(t, p.Clear(0xff0000))
		return p.Clip(PixelRect{1, 0, 2, 1}, func() error {
			check(t, p.Clear(0x0000ff))
			return stop
		})
	})
	if err != stop {
		t.Fatal(err)
	}
	assertRGB(t, p, 3, 1, []byte{255, 0, 0, 0, 0, 255, 0, 0, 0})
	func() {
		defer func() {
			if recover() != stop {
				t.Fatal("lost panic")
			}
		}()
		_ = p.Clip(PixelRect{}, func() error { panic(stop) })
	}()
	var nested func() error
	depth := 0
	nested = func() error {
		depth++
		if depth > 33 {
			t.Fatal("clip limit missing")
		}
		return p.Clip(PixelRect{}, nested)
	}
	if err := nested(); err != ErrRange || depth != 33 {
		t.Fatal(err, depth)
	}
	check(t, p.Clear(0x010203))
	assertRGB(t, p, 3, 1, bytes.Repeat([]byte{1, 2, 3}, 3))
	check(t, p.Resize(1, 1))
	if err := p.Clip(PixelRect{}, p.Close); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestPixelDrawing(t *testing.T) {
	p := pixels(t, 2, 2)
	r := PixelRect{0, 0, 2, 2}
	check(t, p.Gradient(r, 0, 0x010203, 0x040506, 255))
	check(t, p.Pixel(-1, 0, 1, 255))
	check(t, p.Pixel(1, 0, 0x070809, 255))
	assertRGB(t, p, 2, 2, []byte{1, 2, 3, 7, 8, 9, 4, 5, 6, 4, 5, 6})
	check(t, p.Composite([]byte{9, 8, 7}, 1, 1, r, 0, 255))
	assertRGB(t, p, 2, 2, bytes.Repeat([]byte{9, 8, 7}, 4))
	check(t, p.Clear(0))
	check(t, p.Mask([]byte{0, 0, 0, 0, 255, 128}, 3, 2, -1, -1, 0xffffff, 255))
	assertRGB(t, p, 2, 2, []byte{255, 255, 255, 128, 128, 128, 0, 0, 0, 0, 0, 0})

	check(t, p.Resize(20, 20))
	r = PixelRect{5, 5, 10, 10}
	for name, draw := range map[string]func() error{
		"rect":   func() error { return p.Rect(r, 1, 0xff, 255) },
		"border": func() error { return p.Border(r, 2, 1, 0xff, 255) },
		"shadow": func() error { return p.Shadow(r, 2, 4, 0xff, 180) },
		"glass":  func() error { return p.Glass(r, 2, 3, 0xff, 128) },
		"circle": func() error { return p.Circle(10, 10, 5, 0xff, 255) },
		"glow":   func() error { return p.Glow(10, 10, 5, 0xff, 255) },
		"line":   func() error { return p.Line(0, 0, 19, 19, 1, 0xff, 255) },
	} {
		check(t, p.Clear(0))
		check(t, draw())
		buf, err := p.RGB()
		check(t, err)
		if bytes.Count(buf, []byte{0}) == len(buf) {
			t.Errorf("%s produced no pixels", name)
		}
	}
}

func TestPixelDrawingBounds(t *testing.T) {
	p := pixels(t, 1, 1)
	r := PixelRect{0, 0, 1, 1}
	for name, err := range map[string]error{
		"color":      p.Clear(1 << 24),
		"radius":     p.Rect(r, -1, 0, 1),
		"thickness":  p.Border(r, 0, -1, 0, 1),
		"blur":       p.Glass(r, 0, 257, 0, 1),
		"shadow":     p.Shadow(r, 0, 257, 0, 1),
		"NaN":        p.Circle(float32(math.NaN()), 0, 1, 1, 255),
		"infinity":   p.Line(0, 0, float32(math.Inf(1)), 0, 1, 1, 255),
		"coordinate": p.Glow(1048577, 0, 0, 0, 0),
		"bitmap":     p.Composite(nil, 1, 1, r, 0, 255),
		"mask":       p.Mask([]byte{1}, math.MaxInt, 1, 0, 0, 0, 255),
		"offset":     p.Mask([]byte{1}, 1, 1, math.MaxInt, 0, 0, 255),
		"clip":       p.Clip(r, nil),
	} {
		if err != ErrRange {
			t.Errorf("%s: %v", name, err)
		}
	}
	assertRGB(t, p, 1, 1, []byte{0, 0, 0})
}

func TestPixelText(t *testing.T) {
	p := pixels(t, 80, 32)
	font := PixelFont{Size: 18, Bold: true, Tracking: 0.5}
	want, err := font.Measure("Sea")
	check(t, err)
	got, err := p.Text(0, 0, "Sea", font, 0xffffff, 230)
	check(t, err)
	if got <= 0 || got != want {
		t.Fatalf("advance %v, measured %v", got, want)
	}
	for _, bad := range []string{"\xff", strings.Repeat("a", 4097)} {
		if _, err := p.Metrics(bad, font); err != ErrRange {
			t.Fatal(err)
		}
		if _, err := font.Measure(bad); err != ErrRange {
			t.Fatal(err)
		}
		if _, err := p.Text(0, 0, bad, font, 0, 255); err != ErrRange {
			t.Fatal(err)
		}
	}
	if n, err := font.Measure(""); n != 0 || err != nil {
		t.Fatal(n, err)
	}
	if _, err := (PixelFont{Size: 12, Tracking: 65}).Measure("a"); err != ErrRange {
		t.Fatal(err)
	}
}

// One TKA1 mask for 海 at size 16, bearing (-1, 2), advance 8.25.
const seaAtlas = "TKA1\x00\x00\x01\x00" +
	"\x77\x6d\x00\x00\x1c\x00\x00\x00\x03\x00\x02\x00\xff\xff\x02\x00\x10\x02\x10\x00" +
	"\xff\x80\x00\x00\x40\xff"

func TestPixelAtlas(t *testing.T) {
	p := pixels(t, 1, 1)
	alias := *p
	font := PixelFont{Size: 16}
	original, err := p.Metrics("海", font)
	check(t, err)
	if original.Fallback != 0 || original.Missing != 1 {
		t.Fatal(original)
	}
	data := []byte(seaAtlas)
	check(t, alias.SetAtlas(data))
	for i := range data {
		data[i] = 0
	}
	for _, bad := range [][]byte{nil, {}, make([]byte, MaxAtlasBytes+1)} {
		if err := p.SetAtlas(bad); err != ErrRange {
			t.Fatal(err)
		}
	}
	for _, bad := range [][]byte{data, []byte(seaAtlas[:33])} {
		if err := p.SetAtlas(bad); err != ErrAtlas {
			t.Fatal(err)
		}
	}
	check(t, p.Resize(64, 24))
	want := TextMetrics{
		Advance: 8.25, Baseline: 16 * 0.864, Left: -1, Top: 2, Right: 2, Bottom: 4, Fallback: 1,
	}
	for _, bold := range []bool{false, true} {
		if m, err := p.Metrics("海", PixelFont{Size: 16, Bold: bold}); err != nil || m != want {
			t.Fatal(m, err)
		}
	}
	if m, err := p.Metrics("海", PixelFont{Size: 16.5}); err != nil || m.Missing != 1 {
		t.Fatal(m, err)
	}
	if m, err := pixels(t, 1, 1).Metrics("海", font); err != nil || m != original {
		t.Fatal(m, err)
	}
	if n, err := font.Measure("海"); err != nil || n != original.Advance {
		t.Fatal(n, err)
	}
	mixed, err := p.Metrics("A海月", font)
	check(t, err)
	if n, err := p.Text(0, 0, "A海月", font, 0, 0); err != nil || n != mixed.Advance || mixed.Fallback != 1 || mixed.Missing != 1 {
		t.Fatal(mixed, n, err)
	}
	check(t, p.Clip(PixelRect{Width: 2, Height: 4}, func() error {
		if m, err := p.Metrics("海", font); err != nil || m != want {
			t.Fatal(m, err)
		}
		if n, err := p.Text(1, 0, "海", font, 0xffffff, 255); err != nil || n != want.Advance {
			t.Fatal(n, err)
		}
		return nil
	}))
	check(t, p.ClearAtlas())
	if m, err := p.Metrics("海", font); err != nil || m != original {
		t.Fatal(m, err)
	}
	for _, pt := range []struct {
		x, y int
		rgb  Color
	}{{0, 2, 0xffffff}, {1, 2, 0x808080}, {2, 3, 0}} {
		if got, err := p.ColorAt(pt.x, pt.y); err != nil || got != pt.rgb {
			t.Fatal(pt, got, err)
		}
	}
	check(t, p.SetAtlas([]byte(seaAtlas)))
	check(t, alias.Close())
	if _, err := p.Metrics("海", font); err != ErrClosed || p.ClearAtlas() != ErrClosed || p.SetAtlas([]byte(seaAtlas)) != ErrClosed {
		t.Fatal("closed atlas")
	}
}

func TestPixelTextMetrics(t *testing.T) {
	p := pixels(t, 1, 1)
	font := PixelFont{Size: 16}
	spaces, err := p.Metrics("   ", font)
	check(t, err)
	if spaces.Advance <= 0 || spaces.Left != 0 || spaces.Top != 0 || spaces.Right != 0 || spaces.Bottom != 0 {
		t.Fatal(spaces)
	}
	if m, err := p.Metrics("AV", PixelFont{Size: 16, Tracking: -64}); err != nil || m.Advance != 0 {
		t.Fatal(m, err)
	}
	limit := strings.Repeat("é", 2048)
	width, err := font.Measure(limit)
	check(t, err)
	if m, err := p.Metrics(limit, font); err != nil || m.Advance != width {
		t.Fatal(m, err)
	}
	for _, bad := range []PixelFont{{Size: 16, Tracking: 65}, {Size: float32(math.NaN())}} {
		if _, err := p.Metrics("A", bad); err != ErrRange {
			t.Fatal(err)
		}
	}
}

func TestPixelLoadPNG(t *testing.T) {
	p := pixels(t, 1, 1)
	var buf bytes.Buffer
	src := image.NewNRGBA(image.Rect(0, 0, 2, 1))
	src.SetNRGBA(0, 0, color.NRGBA{R: 255, A: 255})
	check(t, png.Encode(&buf, src))
	check(t, p.LoadPNG(buf.Bytes(), PNGOptions{Background: 0x112233}))
	check(t, p.Resize(1, 1))
	check(t, p.LoadPNGExact(buf.Bytes(), 0x112233))
	want := []byte{255, 0, 0, 17, 34, 51}
	assertRGB(t, p, 2, 1, want)
	buf.Reset()
	check(t, png.Encode(&buf, image.NewGray(image.Rect(0, 0, 1, 8193))))
	if err := p.LoadPNGExact(buf.Bytes(), 0); err != PNGTooLarge {
		t.Fatal(err)
	}
	if err := p.LoadPNG(buf.Bytes(), PNGOptions{}); !errors.Is(err, PNGTooLarge) {
		t.Fatal(err)
	}
	if err := p.LoadPNG(buf.Bytes(), PNGOptions{MaxWidth: -1}); err != PNGInvalidOptions {
		t.Fatal(err)
	}
	if err := p.LoadPNG([]byte("bad"), PNGOptions{}); err != PNGInvalid {
		t.Fatal(err)
	}
	assertRGB(t, p, 2, 1, want)
	check(t, p.LoadPNG(buf.Bytes(), PNGOptions{AllowTall: true, MaxHeight: 10}))
	assertRGB(t, p, 1, 10, make([]byte, 30))
	buf.Reset()
	check(t, png.Encode(&buf, image.NewGray16(image.Rect(0, 0, 1, 1))))
	if err := p.LoadPNG(buf.Bytes(), PNGOptions{}); err != PNGUnsupported {
		t.Fatal(err)
	}
}

func TestPixelEncodePNG(t *testing.T) {
	p := pixels(t, 2, 2)
	rgb := []byte{255, 0, 7, 0, 255, 15, 19, 0, 255, 41, 42, 43}
	check(t, p.WriteRGB(rgb))
	var snapshot []byte
	check(t, p.Clip(PixelRect{Width: 1, Height: 1}, func() error {
		var err error
		snapshot, err = p.EncodePNG()
		return err
	}))
	again, err := p.EncodePNG()
	check(t, err)
	if !bytes.Equal(again, snapshot) {
		t.Fatal("clip changed PNG export")
	}
	again[0] = 0 // A caller owns each returned slice.
	assertRGB(t, p, 2, 2, rgb)
	_, err = p.Kitty(1, 1, 1)
	check(t, err)
	check(t, p.Resize(1, 1))
	check(t, p.Close())
	if _, err := p.EncodePNG(); err != ErrClosed {
		t.Fatal(err)
	}

	decoded := pixels(t, 1, 1)
	check(t, decoded.LoadPNGExact(snapshot, 0))
	assertRGB(t, decoded, 2, 2, rgb)
	img, err := png.Decode(bytes.NewReader(snapshot))
	check(t, err)
	if img.Bounds() != image.Rect(0, 0, 2, 2) {
		t.Fatal(img.Bounds())
	}
	for i := 0; i < 4; i++ {
		r, g, b, a := img.At(i%2, i/2).RGBA()
		if byte(r>>8) != rgb[3*i] || byte(g>>8) != rgb[3*i+1] || byte(b>>8) != rgb[3*i+2] || a != 65535 {
			t.Fatal(i, r, g, b, a)
		}
	}
}

func TestPixelKitty(t *testing.T) {
	p := pixels(t, 1, 1)
	check(t, p.Clear(0x010203))
	out, err := p.Kitty(7, 2, 3)
	check(t, err)
	del, err := p.RemoveKitty(7)
	check(t, err)
	if _, err := p.Kitty(0, 1, 1); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := p.Kitty(1, 8192, 8192); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := p.RemoveKitty(0); err != ErrRange {
		t.Fatal(err)
	}
	check(t, p.Close())
	if string(out) != "\x1b_Ga=T,f=24,s=1,v=1,i=7,c=2,r=3,C=1,q=2,m=0;AQID\x1b\\" ||
		string(del) != "\x1b_Ga=d,d=I,i=7,q=2;\x1b\\" {
		t.Fatalf("%q %q", out, del)
	}
}

func TestPixelConcurrentAliases(t *testing.T) {
	p := pixels(t, 2, 1)
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func(alias PixelSurface) {
			defer wg.Done()
			for j := 0; j < 100; j++ {
				if err := alias.Resize(1+j%2, 1); err != nil && err != ErrClosed {
					t.Error(err)
				}
				if _, err := alias.RGB(); err != nil && err != ErrClosed {
					t.Error(err)
				}
			}
			_ = alias.Close()
		}(*p)
	}
	wg.Wait()
}

func TestPixelDrawToCanvas(t *testing.T) {
	p := pixels(t, 2, 1)
	check(t, p.Pixel(1, 0, 0xffffff, 255))
	s, err := New(4, 1)
	check(t, err)
	defer s.Close()
	check(t, s.Fill(0, 0, 4, 1, '.', Style{}))
	check(t, s.SetMode(Mono))
	pane, err := s.View(Rect{1, 0, 2, 1})
	check(t, err)
	check(t, p.DrawToCanvas(pane, s.Area(), ImageOptions{Fit: ImageStretch}))
	got, err := s.Snapshot()
	check(t, err)
	if got != ". @." {
		t.Fatal(got)
	}
	check(t, s.Close())
	if err := p.DrawToCanvas(pane, Rect{}, ImageOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestPixelDrawTo(t *testing.T) {
	p := pixels(t, 2, 2)
	check(t, p.Pixel(0, 0, 0xff00ff, 255))
	src, err := p.RGB()
	check(t, err)
	a, b := surface(t), surface(t)
	for _, opts := range []ImageOptions{{}, {Fit: ImageStretch, Mode: ImageHalf}, {Fit: ImageCover, Mode: ImageMono}} {
		check(t, p.DrawTo(a, a.Area(), opts))
		check(t, b.DrawRGB(b.Area(), src, 2, 2, opts))
		if !bytes.Equal(frame(t, a), frame(t, b)) {
			t.Fatalf("bridge mismatch for %+v", opts)
		}
	}
	if p.DrawTo(nil, b.Area(), ImageOptions{}) != ErrClosed {
		t.Fatal("nil destination")
	}
	check(t, p.Close())
	if p.DrawTo(a, a.Area(), ImageOptions{}) != ErrClosed {
		t.Fatal("closed source")
	}
}

func TestGradient(t *testing.T) {
	const red, blue = 0xff0000, 0x0000ff
	stops := []GradientStop{{0, red, 255}, {.5, red, 255}, {.5, blue, 255}, {1, blue, 255}}
	paint, err := NewGradient(GradientLinear, GradientPad, .5, 0, 4.5, 0, stops)
	check(t, err)
	stops[2].Color = red
	if c, a, err := paint.Sample(2.5, 1.5); err != nil || c != blue || a != 255 {
		t.Fatal("stop copy or hard edge", c, a, err)
	}
	if _, _, err := paint.Sample(float32(math.NaN()), 0); err != ErrRange {
		t.Fatal(err)
	}
	p := pixels(t, 6, 6)
	r := PixelRect{0, 0, 6, 6}
	check(t, p.Clip(PixelRect{1, 0, 5, 6}, func() error { return p.PaintRect(r, 1, paint, 255) }))
	pixel := func(x, y int, want Color) {
		t.Helper()
		if c, err := p.ColorAt(x, y); err != nil || c != want {
			t.Fatalf("pixel (%d,%d) = %06x, want %06x, err %v", x, y, c, want, err)
		}
	}
	pixel(0, 2, 0)
	pixel(1, 2, red)
	pixel(2, 2, blue)
	path, err := NewVectorPath([]PathCommand{MoveTo(0, 0), LineTo(4, 0), LineTo(4, 4), LineTo(0, 4), ClosePath()}, 0)
	check(t, err)
	defer path.Close()
	m := Transform{}.Translate(1, 1)
	check(t, p.Clear(0))
	check(t, p.FillGradient(path, m, EvenOdd, paint, 255))
	pixel(2, 2, blue)
	check(t, p.Clear(0))
	check(t, p.StrokeGradient(path, m, 2, paint, 255))
	pixel(2, 1, blue)
	pixel(2, 2, 0)
	if p.StrokeGradient(path, m, 0, paint, 255) != ErrRange ||
		p.FillGradient(path, m, EvenOdd, Gradient{}, 255) != ErrRange ||
		p.PaintRect(r, 0, Gradient{}, 255) != ErrRange {
		t.Fatal("invalid gradient draw accepted")
	}
	pixel(2, 2, 0)
	check(t, path.Close())
	if p.FillGradient(path, m, NonZero, paint, 255) != ErrPathClosed {
		t.Fatal("closed path accepted")
	}
}

func TestGradientStops(t *testing.T) {
	fade := []GradientStop{{0, 0xff0000, 0}, {1, 0x00ff00, 255}}
	for _, stops := range [][]GradientStop{
		nil, fade[:1], make([]GradientStop, 17), {fade[1], fade[0]},
		{{0, 1 << 24, 255}, fade[1]}, {{float32(math.NaN()), 0, 255}, fade[1]},
	} {
		if _, err := NewGradient(GradientLinear, GradientPad, 0, 0, 1, 0, stops); err != ErrRange {
			t.Fatal(stops, err)
		}
	}
	if _, err := NewGradient(GradientLinear, GradientPad, 0, 0, 0, 0, fade); err != ErrRange {
		t.Fatal("coincident points", err)
	}
	if _, _, err := (Gradient{}).Sample(0, 0); err != ErrRange {
		t.Fatal("zero value", err)
	}
	if _, err := NewGradient(99, GradientPad, 0, 0, 1, 0, fade); err != ErrRange {
		t.Fatal("bad kind", err)
	}
	for _, tc := range []struct {
		kind   GradientKind
		spread GradientSpread
		x, y   float32
	}{
		{GradientLinear, GradientRepeat, -1, 0},
		{GradientRadial, GradientReflect, 0, 3},
		{GradientSweep, GradientPad, -1, 0},
	} {
		g, err := NewGradient(tc.kind, tc.spread, 0, 0, 2, 0, fade)
		check(t, err)
		if c, a, err := g.Sample(tc.x, tc.y); err != nil || c != 0x00ff00 || a != 128 {
			t.Fatal(tc, c, a, err)
		}
	}
}

func BenchmarkGradient(b *testing.B) {
	g, err := NewGradient(GradientLinear, GradientPad, 0, 0, 8, 0, []GradientStop{{0, 0, 255}, {1, 0xffffff, 255}})
	if err != nil {
		b.Fatal(err)
	}
	p, err := NewPixelSurface(8, 8)
	if err != nil {
		b.Fatal(err)
	}
	defer p.Close()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		_, a, err := g.Sample(.5, .5)
		if err != nil {
			b.Fatal(err)
		}
		if err := p.PaintRect(PixelRect{0, 0, 8, 8}, 0, g, a); err != nil {
			b.Fatal(err)
		}
	}
}

func TestPixelHintBarKeepGap(t *testing.T) {
	p := pixels(t, 50, 24)
	items := []Hint{{Key: "A"}, {Key: "B"}, {Key: "Q", Priority: 1}}
	opts := HintBarOptions{KeepGap: true}
	cells, err := MeasureHintBar(5, 1, items, opts)
	check(t, err)
	layout, err := p.HintBar(Rect{0, 0, 50, 24}, 10, 24, items, opts)
	check(t, err)
	if layout == nil || cells.Shown != 2 || !reflect.DeepEqual(layout.Cells, cells) {
		t.Fatal(layout, cells)
	}
	if _, ok := layout.Hit(29, 0); ok {
		t.Fatal("gap received hit")
	}
	if i, ok := layout.Hit(30, 0); !ok || i != 2 {
		t.Fatal(i, ok)
	}
}

func TestPixelHintBar(t *testing.T) {
	p := pixels(t, 256, 128)
	area := Rect{5, 3, 247, 122}
	bare := ""
	items := []Hint{{Key: "W", Label: "Write"}, {Key: "Esc", Label: "Close"}, {Key: "A", Label: strings.Repeat("a", 1024), Compact: &bare}}
	focused := 0
	for v := HintMinimal; v <= HintToolbar; v++ {
		opts := HintBarOptions{Variant: v, Wrap: true, Focused: &focused, Disabled: []int{1}}
		reference, err := MeasureHintBar(24, 5, items, opts)
		check(t, err)
		check(t, p.Clear(0xff00ff))
		var l *PixelHintBarLayout
		check(t, p.Clip(PixelRect{12, 0, 230, 128}, func() error {
			l, err = p.HintBar(area, 10, 24, items, opts)
			return err
		}))
		if l == nil || l.Clip != (Rect{12, 3, 230, 122}) || l.Area != area || !reflect.DeepEqual(l.Cells, reference) {
			t.Fatal(v, l, reference)
		}
		box := l.Rect(l.Cells.Slots[0].Bounds)
		if i, ok := l.Hit(box.X+box.Width-1, box.Y+box.Height-1); !ok || i != 0 {
			t.Fatal(v, box, i, ok)
		}
		rgb, err := p.RGB()
		check(t, err)
		for y := 0; y < 128; y++ {
			for x := 0; x < 256; x++ {
				inside := x >= 12 && x < 242 && y >= 3 && y < 3+reference.Frame.Height*24
				want, active := reference.Hit((x-5)/10, (y-3)/24)
				i, hit := l.Hit(x, y)
				if hit != (inside && active) || hit && i != want {
					t.Fatal(v, x, y, i, hit)
				}
				offset := 3 * (256*y + x)
				if inside == bytes.Equal(rgb[offset:offset+3], []byte{255, 0, 255}) {
					t.Fatal(v, x, y, inside)
				}
			}
		}
	}
}

func TestPixelHintBarFallback(t *testing.T) {
	p := pixels(t, 180, 72)
	area := Rect{0, 0, 180, 72}
	opts := HintBarOptions{Variant: HintFloating}
	items := []Hint{{Key: "W", Label: "Write"}, {Key: "S", Label: "保存"}}
	check(t, p.Clear(0x102030))
	before, err := p.RGB()
	check(t, err)
	if l, err := p.HintBar(area, 10, 24, items, opts); err != nil || l != nil {
		t.Fatal(l, err)
	}
	if l, err := p.HintBar(area, 10, 4, items[:1], opts); err != nil || l != nil {
		t.Fatal(l, err)
	}
	for _, dim := range []int{-1, 0, MaxAxis + 1, math.MaxInt} {
		if l, err := p.HintBar(area, dim, 24, items, opts); err != ErrRange || l != nil {
			t.Fatal(dim, l, err)
		}
		if l, err := p.HintBar(area, 10, dim, items, opts); err != ErrRange || l != nil {
			t.Fatal(dim, l, err)
		}
	}
	for _, bad := range []Rect{{X: -1}, {X: MaxAxis, Width: 1}, {Y: 1, Height: MaxAxis}, {Width: math.MaxInt}} {
		if l, err := p.HintBar(bad, 10, 24, items, opts); err != ErrRange || l != nil {
			t.Fatal(bad, l, err)
		}
	}
	if l, err := p.HintBar(area, 10, 24, items, HintBarOptions{Disabled: []int{2}}); err != ErrRange || l != nil {
		t.Fatal(l, err)
	}
	if l, err := p.HintBar(area, 10, 24, []Hint{{Key: "\xff"}}, opts); err != ErrRange || l != nil {
		t.Fatal(l, err)
	}
	assertRGB(t, p, 180, 72, before)
	if l, err := p.HintBar(area, 10, 24, nil, opts); err != nil || l == nil || l.Cells.Shown != 0 {
		t.Fatal(l, err)
	}
	check(t, p.Close())
	if l, err := p.HintBar(area, 10, 24, nil, opts); err != ErrClosed || l != nil {
		t.Fatal(l, err)
	}
}

func TestPresentHintBarFallback(t *testing.T) {
	p := pixels(t, 2, 3)
	check(t, p.Clear(0x123456))
	before, err := p.RGB()
	check(t, err)
	s := surface(t)
	check(t, s.Resize(22, 6))
	canvas, err := s.View(Rect{1, 1, 18, 4})
	check(t, err)
	items := testHints()
	opts := HintBarOptions{Variant: HintFloating, Wrap: true, Disabled: []int{0}}
	area := Rect{2, 1, 80, 10}
	for _, dst := range []HintBarTarget{s, canvas} {
		for _, mode := range []Mode{RGB, Mono} {
			check(t, s.SetMode(mode))
			check(t, s.Fill(0, 0, 22, 6, '#', Style{}))
			normal, err := dst.HintBar(area, items, opts)
			check(t, err)
			want, err := s.Snapshot()
			check(t, err)
			if !strings.Contains(want, "Enter") {
				t.Fatal(want)
			}
			for _, clipped := range []bool{false, true} {
				check(t, s.Fill(0, 0, 22, 6, '#', Style{}))
				draw := func() error {
					bar, err := p.PresentHintBar(dst, area, items, opts)
					if !reflect.DeepEqual(bar, normal) {
						t.Fatal(bar, normal, err)
					}
					return err
				}
				if clipped {
					check(t, p.Clip(PixelRect{0, 1, 1, 1}, draw))
				} else {
					check(t, draw())
				}
				got, err := s.Snapshot()
				check(t, err)
				if got != want {
					t.Fatalf("got %q, want %q", got, want)
				}
				assertRGB(t, p, 2, 3, before)
			}
		}
	}
	frame(t, s)
	if _, err := p.PresentHintBar(canvas, area, items, HintBarOptions{Gap: -1}); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := p.PresentHintBar(s, Rect{X: -1}, items, opts); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := p.PresentHintBar((*Canvas)(nil), area, items, opts); err != ErrClosed {
		t.Fatal(err)
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid input changed cells")
	}
	check(t, s.Resize(12, 2))
	if _, err := p.PresentHintBar(canvas, area, items, opts); err != ErrClosed {
		t.Fatal(err)
	}
	check(t, p.Close())
	if _, err := p.PresentHintBar(s, area, items, opts); err != ErrClosed {
		t.Fatal(err)
	}
}
