//go:build tidal_pixels && cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"math"
	"sync"
	"testing"
)

func TestVectorPathContours(t *testing.T) {
	cmds := []PathCommand{
		MoveTo(3, 3), LineTo(17, 3), QuadraticTo(23, 4, 19, 13), CubicTo(17, 18, 2, 19, 3, 3), ClosePath(),
		MoveTo(7, 7), LineTo(11, 7), LineTo(11, 10), LineTo(7, 10), ClosePath(),
	}
	path, err := NewVectorPath(cmds, .125)
	check(t, err)
	defer path.Close()
	for i := range cmds {
		cmds[i] = ClosePath()
	}
	m := Transform{}.Scale(1.5, 1.25).Translate(4, 2)
	if m != Affine(1.5, 0, 0, 1.25, 4, 2) {
		t.Fatal(m)
	}
	s := pixels(t, 48, 32)
	check(t, s.Clear(0x172330))
	check(t, s.FillPath(path, m, EvenOdd, 0x64ced3, 178))
	inside, err := path.Contains(m, EvenOdd, 17, 12)
	if err != nil || inside {
		t.Fatal(inside, err)
	}
	inside, err = path.Contains(m, NonZero, 17, 12)
	if err != nil || !inside {
		t.Fatal(inside, err)
	}
	rgb, err := s.RGB()
	check(t, err)
	at := func(x, y int) []byte { i := 3 * (y*48 + x); return rgb[i : i+3] }
	bg := []byte{0x17, 0x23, 0x30}
	if !bytes.Equal(at(17, 12), bg) || bytes.Equal(at(24, 11), bg) {
		t.Fatal("wrong fill or hole")
	}
	check(t, s.StrokePath(path, m, 1.75, 0xffdf97, 211))
	if hit, err := path.ContainsStroke(m, 1.75, 9, 6); err != nil || !hit {
		t.Fatal(hit, err)
	}
	before := at(9, 6)
	rgb, err = s.RGB()
	check(t, err)
	if bytes.Equal(at(9, 6), before) {
		t.Fatal("missing stroke")
	}
	check(t, s.Close())
	if err := s.FillPath(path, m, EvenOdd, 0, 255); err != ErrClosed {
		t.Fatal(err)
	}

	// The same path on another surface. Clips affect painting only.
	s = pixels(t, 1, 1)
	check(t, s.Resize(48, 32))
	check(t, s.Clip(PixelRect{16, 10, 4, 5}, func() error {
		if hit, err := path.Contains(m, NonZero, 24, 11); err != nil || !hit {
			t.Fatal(hit, err)
		}
		return s.FillPath(path, m, NonZero, 0xff00ff, 255)
	}))
	rgb, err = s.RGB()
	check(t, err)
	if !bytes.Equal(at(17, 12), []byte{255, 0, 255}) || !bytes.Equal(at(24, 11), []byte{0, 0, 0}) {
		t.Fatal("incorrect clip")
	}
}

func TestVectorPathOpenAndTransforms(t *testing.T) {
	cmds := []PathCommand{MoveTo(1, 1), LineTo(9, 1), LineTo(9, 9)}
	p, err := NewVectorPath(cmds, 0)
	check(t, err)
	defer p.Close()
	m := Transform{}
	if hit, err := p.Contains(m, EvenOdd, 6, 3); err != nil || !hit {
		t.Fatal(hit, err)
	}
	if hit, err := p.ContainsStroke(m, 1, 5, 5); err != nil || hit {
		t.Fatal(hit, err)
	}
	closed, err := NewVectorPath(append(cmds, ClosePath()), .2)
	check(t, err)
	defer closed.Close()
	if hit, err := closed.ContainsStroke(m, 1, 5, 5); err != nil || !hit {
		t.Fatal(hit, err)
	}
	m = m.Scale(1, 2).Then(Transform{}.Rotate(math.Pi/2).Translate(20, 3))
	if hit, err := p.Contains(m, EvenOdd, 14, 9); err != nil || !hit {
		t.Fatal(m, hit, err)
	}
	for _, v := range []struct {
		x    float32
		want bool
	}{{18.75, true}, {19.25, false}} {
		// The top edge is now vertical at x=18. Stroke width stays in pixels.
		if hit, err := p.ContainsStroke(m, 2, v.x, 9); err != nil || hit != v.want {
			t.Fatal(v, hit, err)
		}
	}
	if hit, err := p.Contains(Transform{}.Scale(0, 0), EvenOdd, 6, 3); err != nil || hit {
		t.Fatal("collapsed transform became identity", err)
	}
}

func TestVectorPathVertexLimit(t *testing.T) {
	commands := make([]PathCommand, 1024)
	commands[0] = MoveTo(0, 0)
	for i := 1; i < len(commands); i++ {
		commands[i] = LineTo(float32(i), 0)
	}
	path, err := NewVectorPath(commands, 0)
	check(t, err)
	check(t, path.Close())
	// Same command count, but the curve needs multiple vertices.
	commands[len(commands)-1] = QuadraticTo(1022, 20, 1024, 0)
	if path, err := NewVectorPath(commands, 0); err != ErrRange {
		path.Close()
		t.Fatal("accepted excess flattened points", err)
	}
}

func TestVectorPathValidation(t *testing.T) {
	nan := float32(math.NaN())
	a, b := MoveTo(1, 1), LineTo(3, 3)
	for _, cmds := range [][]PathCommand{
		nil, make([]PathCommand, 1025), {b}, {ClosePath()}, {a, b, ClosePath(), b},
		{a, LineTo(nan, 0)}, {a, QuadraticTo(0, 1, 2, 1<<21)}, {a, CubicTo(2, 1, nan, 0, 1, 2)},
	} {
		if p, err := NewVectorPath(cmds, 0); err != ErrRange {
			p.Close()
			t.Fatalf("accepted malformed path of length %d: %v", len(cmds), err)
		}
	}
	for _, tol := range []float32{nan, -1, .0001, 4097} {
		if p, err := NewVectorPath([]PathCommand{a, b}, tol); err != ErrRange {
			p.Close()
			t.Fatal(tol, err)
		}
	}
	p, err := NewVectorPath([]PathCommand{a, b, LineTo(1, 3)}, 0)
	check(t, err)
	defer p.Close()
	s := pixels(t, 8, 8)
	m := Transform{}
	for _, bad := range []Transform{m.Translate(nan, 0), m.Scale(1<<20, 1), m.Rotate(math.Inf(1))} {
		if err := s.FillPath(p, bad, EvenOdd, 0xff0000, 255); err != ErrRange {
			t.Fatal(bad, err)
		}
		if _, err := p.Contains(bad, EvenOdd, 1, 2); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	for _, w := range []float32{0, -1, 16385, nan} {
		if err := s.StrokePath(p, m, w, 0xffffff, 255); err != ErrRange {
			t.Fatal(w, err)
		}
		if _, err := p.ContainsStroke(m, w, 1, 2); err != ErrRange {
			t.Fatal(w, err)
		}
	}
	if _, err := p.Contains(m, 2, 1, 2); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := p.ContainsStroke(m, 1, nan, 2); err != ErrRange {
		t.Fatal(err)
	}
	if s.FillPath(p, m, 2, 0xff0000, 255) != ErrRange || s.StrokePath(p, m, 2, 1<<24, 255) != ErrRange {
		t.Fatal("invalid draw accepted")
	}
	assertRGB(t, s, 8, 8, make([]byte, 8*8*3))
}

func TestVectorPathClose(t *testing.T) {
	p, err := NewVectorPath([]PathCommand{MoveTo(0, 0), LineTo(2, 2)}, 0)
	check(t, err)
	defer p.Close()
	alias := *p
	s := pixels(t, 4, 4)
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < 100; i++ {
			if err := s.StrokePath(&alias, Transform{}, 1, 0xffffff, 255); err != nil && err != ErrPathClosed {
				t.Error(err)
			}
		}
	}()
	check(t, p.Close())
	wg.Wait()
	for _, closed := range []*VectorPath{p, &alias, {}, nil} {
		check(t, closed.Close())
		if _, err := closed.Contains(Transform{}, EvenOdd, 1, 1); err != ErrPathClosed {
			t.Fatal(err)
		}
		if err := s.FillPath(closed, Transform{}, NonZero, 0, 0); err != ErrPathClosed {
			t.Fatal(err)
		}
	}
}

func BenchmarkVectorPathReuse(b *testing.B) {
	s, err := NewPixelSurface(32, 32)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	p, err := NewVectorPath([]PathCommand{MoveTo(2, 2), QuadraticTo(15, 12, 6, 18), ClosePath()}, 0)
	if err != nil {
		b.Fatal(err)
	}
	defer p.Close()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		m := Transform{}.Translate(float32(i%10), 0)
		if err := s.FillPath(p, m, EvenOdd, 0x64ced3, 178); err != nil {
			b.Fatal(err)
		}
		if err := s.StrokePath(p, m, 1.75, 0xffdf97, 211); err != nil {
			b.Fatal(err)
		}
		if _, err := p.Contains(m, EvenOdd, 5, 5); err != nil {
			b.Fatal(err)
		}
		if _, err := p.ContainsStroke(m, 1.75, 5, 5); err != nil {
			b.Fatal(err)
		}
	}
}
