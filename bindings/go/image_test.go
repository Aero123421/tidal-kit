//go:build cgo && (linux || darwin || (windows && amd64))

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

func TestCanvasImages(t *testing.T) {
	s, err := New(7, 3)
	check(t, err)
	defer s.Close()
	check(t, s.Fill(0, 0, 7, 3, '.', Style{}))
	parent, err := s.View(Rect{1, 0, 5, 2})
	check(t, err)
	pane, err := parent.View(Rect{1, 1, 99, 99})
	check(t, err)
	area := Rect{2, 0, 99, 99} // Only two cells at (4, 1) remain.
	size, ok, err := pane.MeasureImage(area)
	check(t, err)
	if !ok || size != (ImageMetrics{16, 16, 8, 8, PaneCells}) {
		t.Fatal(size, ok)
	}
	src := []byte{0, 0, 0, 255, 255, 255}
	opts := ImageOptions{Fit: ImageStretch, Mode: ImageMono}
	check(t, pane.DrawRGB(area, src, 2, 1, opts))
	for _, r := range []Rect{{4, 0, 1, 1}, {0, 1, 1, 1}, {math.MaxInt32, 0, 99, 99}} {
		if _, ok, err := pane.MeasureImage(r); ok || err != nil {
			t.Fatal(r, ok, err)
		}
		check(t, pane.DrawRGB(r, src, 2, 1, opts))
		if err := pane.DrawRGB(r, src[:3], 2, 1, opts); err != ErrRange {
			t.Fatal("invalid source", err)
		}
	}
	got, err := s.Snapshot()
	check(t, err)
	if got != ".......\n.... @.\n......." {
		t.Fatalf("image escaped its view or fit before clipping: %q", got)
	}
	check(t, s.Resize(8, 3))
	if _, _, err := pane.MeasureImage(area); err != ErrClosed {
		t.Fatal("stale measurement", err)
	}
	if err := pane.DrawRGB(area, src, 2, 1, opts); err != ErrClosed {
		t.Fatal("stale drawing", err)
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

type imageApp struct {
	protocol ImageProtocol
	calls    int
}

func (a *imageApp) ImageProtocol() ImageProtocol {
	a.calls++
	return a.protocol
}

func (a *imageApp) Event(Event) Action { return Redraw }

func (a *imageApp) Draw(s *Surface) error {
	return s.DrawRGB(s.Area(), []byte{255, 255, 255, 0, 0, 0}, 1, 2, ImageOptions{Mode: ImageHalf})
}

func TestScreenImageMode(t *testing.T) {
	t.Setenv("NO_COLOR", "1")
	screen, err := NewTestScreen(&imageApp{}, 1, 1, Options{})
	check(t, err)
	defer screen.Close()
	wantStep(t, screen, 0, true, true)
	wantGrid(t, screen, "▀")
	check(t, screen.SetMode(Mono))
	wantStep(t, screen, 0, true, true)
	wantGrid(t, screen, "=")
	if err := screen.SetMode(Mode(42)); err != ErrRange {
		t.Fatal(err)
	}
	wantStep(t, screen, 0, false, false)
	check(t, screen.SetMode(Indexed))
	wantStep(t, screen, 0, true, true)
	wantGrid(t, screen, "▀")
	check(t, screen.Close())
	if err := screen.SetMode(RGB); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestImageProtocol(t *testing.T) {
	if got, err := (TerminalOptions{}).imageSettings(noopApp{}); err != nil || got.protocol != ImagesCells {
		t.Fatal("missing hook", got, err)
	}
	for _, protocol := range []ImageProtocol{ImagesCells, ImagesAuto, ImagesKitty, ImagesSixel} {
		app := &imageApp{protocol: protocol}
		s, err := NewTestScreen(app, 1, 1, Options{})
		check(t, err)
		for i := 0; i < 2; i++ {
			_, err = s.Dispatch(Event{Kind: Key, Code: Right})
			check(t, err)
			n, drew, err := s.Step(0)
			check(t, err)
			if !drew || (n != 0) != (i == 0) {
				t.Fatalf("protocol %d step %d: drew=%t n=%d", protocol, i, drew, n)
			}
			text, err := s.Snapshot()
			check(t, err)
			if text != "▀" {
				t.Fatalf("headless output %q", text)
			}
		}
		check(t, s.Close())
		if app.calls != 1 {
			t.Fatalf("ImageProtocol called %d times", app.calls)
		}
	}
}

func TestImageProtocolValidation(t *testing.T) {
	reject := func(protocol ImageProtocol, term TerminalOptions) {
		t.Helper()
		app := &imageApp{protocol: protocol}
		options := Options{Terminal: term}
		if err := Run(app, options); err != ErrRange {
			t.Fatalf("Run with protocol %d and %+v: %v", protocol, term, err)
		}
		if _, err := NewTestScreen(app, 4, 2, options); err != ErrRange {
			t.Fatalf("NewTestScreen with protocol %d and %+v: %v", protocol, term, err)
		}
	}
	reject(ImagesSixel+1, TerminalOptions{})
	for _, term := range []TerminalOptions{{InlineRows: 1}, {ControllingTTY: true}} {
		reject(ImagesKitty, term)
		reject(ImagesSixel, term)
		s, err := NewTestScreen(&imageApp{protocol: ImagesAuto}, 4, 2, Options{Terminal: term})
		check(t, err)
		check(t, s.Close())
	}
}

type sizedImageApp struct {
	imageApp
	w, h, cellCalls int
}

func (a *sizedImageApp) SixelCell() (int, int) {
	a.cellCalls++
	return a.w, a.h
}

func TestSixelCell(t *testing.T) {
	for _, size := range [][2]int{{1, 256}, {256, 1}, {12, 24}} {
		app := &sizedImageApp{imageApp: imageApp{protocol: ImagesSixel}, w: size[0], h: size[1]}
		screen, err := NewTestScreen(app, 1, 1, Options{})
		check(t, err)
		for i := 0; i < 2; i++ {
			_, err = screen.Dispatch(Event{Kind: Key, Code: Right})
			check(t, err)
			_, _, err = screen.Step(0)
			check(t, err)
		}
		text, err := screen.Snapshot()
		check(t, err)
		check(t, screen.Close())
		if text != "▀" || app.calls != 1 || app.cellCalls != 1 {
			t.Fatal(text, app.calls, app.cellCalls)
		}
	}
}

func TestSixelCellValidation(t *testing.T) {
	reject := func(protocol ImageProtocol, w, h int) {
		t.Helper()
		app := &sizedImageApp{imageApp: imageApp{protocol: protocol}, w: w, h: h}
		if err := Run(app, Options{}); err != ErrRange {
			t.Fatalf("Run with protocol %d, %dx%d: %v", protocol, w, h, err)
		}
		if _, err := NewTestScreen(app, 1, 1, Options{}); err != ErrRange {
			t.Fatalf("NewTestScreen with protocol %d, %dx%d: %v", protocol, w, h, err)
		}
	}
	for _, protocol := range []ImageProtocol{ImagesCells, ImagesAuto, ImagesKitty} {
		reject(protocol, 12, 24)
	}
	for _, size := range [][2]int{{0, 0}, {0, 1}, {1, 0}, {-1, 16}, {257, 1}, {1, 257}, {8, math.MaxInt}} {
		reject(ImagesSixel, size[0], size[1])
	}
}

func TestMeasureImageClippingAndResize(t *testing.T) {
	s, err := New(12, 6)
	check(t, err)
	defer s.Close()
	check(t, s.Fill(0, 0, 12, 6, 'x', Style{}))
	_ = frame(t, s)
	area := Rect{X: 2, Y: 1, Width: 11, Height: 3}
	got, ok, err := s.MeasureImage(area)
	check(t, err)
	if !ok || got != (ImageMetrics{80, 48, 40, 24, PaneCells}) {
		t.Fatal(got, ok)
	}
	for _, empty := range []Rect{{}, {Width: 2}, {Height: 2}, {X: 12, Width: 1, Height: 1}, {Y: 6, Width: 1, Height: 1}} {
		if m, visible, err := s.MeasureImage(empty); m != (ImageMetrics{}) || visible || err != nil {
			t.Fatal(empty, m, visible, err)
		}
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("measurement changed the frame")
	}
	check(t, s.Resize(14, 3))
	check(t, s.SetMode(Mono))
	got, ok, err = s.MeasureImage(area)
	check(t, err)
	if !ok || got != (ImageMetrics{88, 32, 44, 16, PaneCells}) {
		t.Fatal(got, ok)
	}
}

func TestMeasureImageBudget(t *testing.T) {
	s, err := New(1, 1)
	check(t, err)
	defer s.Close()
	for _, tc := range []struct{ w, h, rw, rh int }{
		{8192, 2, 4096, 2},     // horizontal limit
		{4, 8192, 1, 4096},     // vertical limit
		{512, 256, 1024, 1024}, // total pixel limit
	} {
		check(t, s.Resize(tc.w, tc.h))
		m, ok, err := s.MeasureImage(s.Area())
		check(t, err)
		want := ImageMetrics{tc.w * 8, tc.h * 16, tc.rw, tc.rh, PaneCells}
		if !ok || m != want {
			t.Fatalf("measure %dx%d: got %+v, %t, want %+v", tc.w, tc.h, m, ok, want)
		}
	}
}

func TestMeasureImageInvalidInput(t *testing.T) {
	s := surface(t)
	invalid := []Rect{{X: -1}, {Y: -1}, {Width: -1}, {Height: -1}}
	if math.MaxInt > math.MaxInt32 {
		invalid = append(invalid, Rect{X: math.MaxInt, Width: 1, Height: 1})
	}
	for _, r := range invalid {
		if got, ok, err := s.MeasureImage(r); got != (ImageMetrics{}) || ok || err != ErrRange {
			t.Fatal(r, got, ok, err)
		}
	}
	check(t, s.Close())
	if _, ok, err := s.MeasureImage(Rect{}); ok || err != ErrClosed {
		t.Fatal(ok, err)
	}
}

func BenchmarkMeasureImage(b *testing.B) {
	s, err := New(57, 16)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	pane := Rect{Y: 1, Width: 57, Height: 14}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, ok, err := s.MeasureImage(pane); err != nil || !ok {
			b.Fatal(ok, err)
		}
	}
}
