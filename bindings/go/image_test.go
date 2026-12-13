//go:build cgo && (linux || darwin)

package tidal

import (
	"bytes"
	"math"
	"testing"
)

func TestDrawRGB(t *testing.T) {
	s, err := New(4, 1)
	check(t, err)
	defer s.Close()
	check(t, s.Fill(0, 0, 4, 1, '.', Style{}))
	src := []byte{0, 0, 0, 255, 255, 255}
	area := Rect{2, 0, 100, 100}
	opts := ImageOptions{Fit: ImageStretch, Mode: ImageMono}
	check(t, s.DrawRGB(area, src, 2, 1, opts))
	check(t, s.DrawRGB(Rect{4, 0, 1, 1}, src, 2, 1, ImageOptions{}))
	got, err := s.Snapshot()
	check(t, err)
	if got != ".. @" {
		t.Fatalf("clipped image %q", got)
	}
	check(t, s.SetMode(Mono))
	check(t, s.DrawRGB(Rect{0, 0, 2, 1}, src, 2, 1, ImageOptions{Fit: ImageStretch, Mode: ImageHalf}))
	got, err = s.Snapshot()
	check(t, err)
	if got != " @ @" || bytes.Contains(frame(t, s), []byte("38;")) {
		t.Fatalf("mono %q", got)
	}
	check(t, s.SetMode(RGB))
	check(t, s.DrawRGB(s.Area(), src, 2, 1, ImageOptions{Fit: ImageCover, Mode: ImageHalf}))
	if b := frame(t, s); !bytes.Contains(b, []byte("▀")) {
		t.Fatalf("half %q", b)
	}
	check(t, s.DrawRGB(s.Area(), src, 2, 1, ImageOptions{}))
	_, err = s.Text(0, 0, "OK", Style{})
	check(t, err)
	if b := frame(t, s); !bytes.Contains(b, []byte("OK")) {
		t.Fatalf("overlay %q", b)
	}
	check(t, s.DrawRGB(s.Area(), src, 2, 1, ImageOptions{}))
	_, err = s.Text(0, 0, "OK", Style{})
	check(t, err)
	if len(frame(t, s)) != 0 {
		t.Fatal("unnecessary redraw")
	}
}

func TestDrawRGBRejectsInvalidInput(t *testing.T) {
	s := surface(t)
	r := s.Area()
	src := []byte{1, 2, 3}
	opts := ImageOptions{}
	check(t, s.Fill(0, 0, 40, 8, '!', Style{}))
	_ = frame(t, s)
	for name, err := range map[string]error{
		"empty":      s.DrawRGB(r, nil, 0, 0, opts),
		"length":     s.DrawRGB(r, src, 2, 1, opts),
		"dimensions": s.DrawRGB(r, src, math.MaxInt, math.MaxInt, opts),
		"area":       s.DrawRGB(Rect{X: -1}, src, 1, 1, opts),
		"mode":       s.DrawRGB(r, src, 1, 1, ImageOptions{Mode: 3}),
		"fit":        s.DrawRGB(r, src, 1, 1, ImageOptions{Fit: 3}),
		"background": s.DrawRGB(r, src, 1, 1, ImageOptions{Background: 1 << 24}),
	} {
		if err != ErrRange {
			t.Errorf("%s: %v", name, err)
		}
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid call modified the grid")
	}
	check(t, s.Close())
	if err := s.DrawRGB(r, src, 1, 1, opts); err != ErrClosed {
		t.Fatal(err)
	}
}
