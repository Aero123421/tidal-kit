//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"math"
	"sync"
	"testing"
)

func testView(t testing.TB, sw, sh, w, h int) ImageViewport {
	t.Helper()
	v, err := NewImageViewport(sw, sh, w, h)
	if err != nil {
		t.Fatal(err)
	}
	return v
}

func TestImageViewportCoordinates(t *testing.T) {
	v := testView(t, 200, 100, 400, 400)
	if w, h := v.SourceSize(); w != 200 || h != 100 || v.Scale() != 2 || v.Zoom() != 1 {
		t.Fatal(w, h, v.Scale(), v.Zoom())
	}
	for _, tc := range []struct {
		x, y   float64
		sx, sy int
		hit    bool
	}{
		{0, 100, 0, 0, true}, {399.5, 299.5, 199, 99, true}, {11, 99.999, 0, 0, false},
		{0, 300, 0, 0, false}, {400, 150, 0, 0, false}, {-0.5, 200, 0, 0, false},
	} {
		x, y, hit, err := v.PixelAt(tc.x, tc.y)
		if err != nil || hit != tc.hit || x != tc.sx || y != tc.sy {
			t.Fatalf("PixelAt(%v,%v) = %d,%d,%v,%v", tc.x, tc.y, x, y, hit, err)
		}
	}
	if x, y, err := v.Project(.5, .5); err != nil || x != 1 || y != 101 {
		t.Fatal(x, y, err)
	}
	for _, pos := range [][2]float64{{130.75, 183.25}, {-1.2, 327.1}} {
		sx, sy, err := v.Unproject(pos[0], pos[1])
		check(t, err)
		trial := v
		if pos[0] >= 0 {
			check(t, trial.ZoomAt(4, pos[0], pos[1]))
		}
		x, y, err := trial.Project(sx, sy)
		if err != nil || math.Abs(x-pos[0]) > 1e-9 || math.Abs(y-pos[1]) > 1e-9 || v.Zoom() != 1 {
			t.Fatal(x, y, err, trial)
		}
	}
	check(t, v.ZoomAt(4, 200, 200))
	check(t, v.Drag(8, -4))
	if x, y := v.Center(); x != 99 || y != 50.5 {
		t.Fatal(x, y)
	}
	check(t, v.MoveTo(-1<<20, 1<<20))
	if x, y := v.Center(); x != 25 || y != 75 {
		t.Fatal(x, y)
	}
	check(t, v.Resize(8, 64))
	if w, h := v.Size(); w != 8 || h != 64 || v.Zoom() != 4 {
		t.Fatal(w, h, v.Zoom())
	}
	if x, y := v.Center(); x != 25 || y != 50 {
		t.Fatal(x, y)
	}
	check(t, v.ZoomAt(1<<20, 0, 0))
	if v.Zoom() != 8192 {
		t.Fatal(v.Zoom())
	}
	check(t, v.Reset())
	if v != testView(t, 200, 100, 8, 64) {
		t.Fatal(v)
	}
}

func TestImageViewportValidation(t *testing.T) {
	for _, tc := range [][4]int{{0, 1, 1, 1}, {1, 8193, 1, 1}, {8193, 1, 1, 1}, {1, 1, -1, 2}, {1, 1, 1, 65536}, {math.MaxInt, 1, 1, 1}} {
		if _, err := NewImageViewport(tc[0], tc[1], tc[2], tc[3]); err != ErrSize {
			t.Fatal(tc, err)
		}
	}
	v := testView(t, 8192, 8192, 65535, 65535)
	before := v
	if v.Resize(0, 4) != ErrSize || v.Resize(65536, 1) != ErrSize || v.Resize(3, math.MaxInt) != ErrSize || v != before {
		t.Fatal("resize changed geometry")
	}
	for _, bad := range []float64{math.NaN(), math.Inf(1), math.Inf(-1), 1<<20 + 1, -1<<20 - 1} {
		if v.ZoomAt(bad, 0, 0) != ErrRange || v.ZoomAt(2, 0, bad) != ErrRange ||
			v.MoveTo(bad, 1) != ErrRange || v.Drag(1, bad) != ErrRange || v != before {
			t.Fatal(bad, v)
		}
		if _, _, err := v.Project(bad, 1); err != ErrRange {
			t.Fatal(bad, err)
		}
		if _, _, err := v.Unproject(0, bad); err != ErrRange {
			t.Fatal(bad, err)
		}
		if _, _, ok, err := v.PixelAt(bad, 1); ok || err != ErrRange {
			t.Fatal(bad, ok, err)
		}
	}
	var zero ImageViewport
	if zero.Scale() != 0 || zero.Reset() != ErrRange || zero.Resize(2, 2) != ErrRange || zero.Drag(0, 0) != ErrRange {
		t.Fatal("accepted zero viewport")
	}
	if _, _, ok, err := zero.PixelAt(1, 1); ok || err != ErrRange {
		t.Fatal(ok, err)
	}
}

func TestDrawViewSampling(t *testing.T) {
	src, dst := pixels(t, 2, 1), pixels(t, 6, 6)
	redBlue := []byte{255, 0, 0, 0, 0, 255}
	check(t, src.WriteRGB(redBlue))
	v := testView(t, 2, 1, 4, 4)
	check(t, dst.Clear(0x010203))
	check(t, dst.DrawView(src, v, 1, 1, SampleAuto, 255))
	want := bytes.Repeat([]byte{1, 2, 3}, 36)
	for _, row := range []int{2, 3} {
		copy(want[3*(6*row+1):], []byte{255, 0, 0, 255, 0, 0, 0, 0, 255, 0, 0, 255})
	}
	assertRGB(t, dst, 6, 6, want)
	check(t, dst.Clear(0))
	check(t, dst.Clip(PixelRect{2, 2, 2, 1}, func() error {
		return dst.DrawView(src, v, 1, 1, SampleLinear, 128)
	}))
	want = make([]byte, 6*6*3)
	copy(want[3*(6*2+2):], []byte{96, 0, 32, 32, 0, 96})
	assertRGB(t, dst, 6, 6, want)
	check(t, dst.Resize(1, 1))
	check(t, v.Resize(1, 1))
	check(t, dst.DrawView(src, v, 0, 0, SampleAuto, 255))
	assertRGB(t, dst, 1, 1, []byte{128, 0, 128})
	check(t, dst.DrawView(src, v, 0, 0, SampleNearest, 255))
	assertRGB(t, dst, 1, 1, redBlue[3:])
	check(t, dst.DrawView(src, v, 0, 0, SampleLinear, 0))
	assertRGB(t, dst, 1, 1, redBlue[3:])
	assertRGB(t, src, 2, 1, redBlue)
}

func TestDrawViewPixelCenters(t *testing.T) {
	src, dst := pixels(t, 7, 5), pixels(t, 15, 16)
	for y := 0; y < 5; y++ {
		for x := 0; x < 7; x++ {
			check(t, src.Pixel(x, y, Color(1+7*y+x), 255))
		}
	}
	v := testView(t, 7, 5, 14, 13)
	check(t, v.ZoomAt(1.25, 4.1, 7.6))
	check(t, v.Drag(-.8, .4))
	const ox, oy = -1, 2
	check(t, dst.DrawView(src, v, ox, oy, SampleNearest, 255))
	want := make([]byte, 15*16*3)
	for y := 0; y < 16; y++ {
		for x := 0; x < 15; x++ {
			sx, sy, ok, err := v.PixelAt(float64(x-ox)+.5, float64(y-oy)+.5)
			check(t, err)
			if ok {
				want[3*(15*y+x)+2] = byte(1 + 7*sy + sx)
			}
		}
	}
	assertRGB(t, dst, 15, 16, want)
}

func TestDrawViewInvalid(t *testing.T) {
	src, dst := pixels(t, 2, 1), pixels(t, 2, 1)
	alias := *dst
	v := testView(t, 2, 1, 2, 1)
	check(t, src.Clear(0xffffff))
	for _, err := range []error{
		dst.DrawView(src, ImageViewport{}, 0, 0, SampleAuto, 255),
		dst.DrawView(src, testView(t, 1, 2, 2, 1), 0, 0, SampleAuto, 255),
		dst.DrawView(src, v, 0, 0, Sampling(3), 255),
		dst.DrawView(src, v, -1<<20-1, 0, SampleAuto, 255),
		dst.DrawView(src, v, 0, math.MaxInt, SampleAuto, 255),
		dst.DrawView(dst, v, 0, 0, SampleAuto, 255),
		dst.DrawView(&alias, v, 0, 0, SampleAuto, 0),
	} {
		if err != ErrRange {
			t.Fatal(err)
		}
	}
	assertRGB(t, dst, 2, 1, make([]byte, 6))
	check(t, dst.DrawView(src, v, -1, 0, SampleAuto, 255))
	assertRGB(t, dst, 2, 1, []byte{255, 255, 255, 0, 0, 0})
	check(t, src.Close())
	for _, closed := range []*PixelSurface{src, nil, {}} {
		if dst.DrawView(closed, v, 0, 0, SampleAuto, 255) != ErrClosed || closed.DrawView(dst, v, 0, 0, SampleAuto, 255) != ErrClosed {
			t.Fatal("closed surface accepted")
		}
	}
}

func TestDrawViewOppositeDirections(t *testing.T) {
	a, b := pixels(t, 4, 4), pixels(t, 4, 4)
	v := testView(t, 4, 4, 4, 4)
	var wg sync.WaitGroup
	draw := func(dst, src *PixelSurface) {
		defer wg.Done()
		for i := 0; i < 200; i++ {
			if err := dst.DrawView(src, v, 0, 0, SampleAuto, 255); err != nil && err != ErrClosed {
				t.Error(err)
				return
			}
		}
		if err := dst.Close(); err != nil {
			t.Error(err)
		}
	}
	wg.Add(2)
	go draw(a, b)
	go draw(b, a)
	wg.Wait()
}

func BenchmarkImageViewport(b *testing.B) {
	src, err := NewPixelSurface(32, 32)
	if err != nil {
		b.Fatal(err)
	}
	defer src.Close()
	dst, err := NewPixelSurface(32, 32)
	if err != nil {
		b.Fatal(err)
	}
	defer dst.Close()
	v := testView(b, 32, 32, 24, 24)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := v.ZoomAt(float64(i%3+1), 12, 12); err != nil {
			b.Fatal(err)
		}
		if _, _, hit, err := v.PixelAt(12.5, 12.5); err != nil || !hit {
			b.Fatal(hit, err)
		}
		if err := dst.DrawView(src, v, 4, 4, SampleAuto, 255); err != nil {
			b.Fatal(err)
		}
	}
}
