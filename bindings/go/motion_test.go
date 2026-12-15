//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"errors"
	"math"
	"testing"
	"time"
)

func TestBezier(t *testing.T) {
	// x=t^3, so x=1/8 samples y at t=1/2.
	cubic, err := NewBezier(0, 0, 0, 1)
	check(t, err)
	over, err := NewBezier(1, 2, 0, 2)
	check(t, err)
	for _, tc := range []struct {
		curve   Bezier
		x, want float64
	}{
		{Bezier{}, .2, .2}, {Linear(), .25, .25}, {Ease(), .5, .802403387584857},
		{EaseIn(), .5, .31535681257254}, {EaseOut(), .5, .68464318742746}, {EaseInOut(), .5, .5},
		{cubic, .125, .5}, {over, .5, 1.625}, {over, -1, 0}, {over, 2, 1},
	} {
		if got, err := tc.curve.At(tc.x); err != nil || math.Abs(got-tc.want) > 1e-12 || math.IsNaN(got) {
			t.Fatal(tc, got, err)
		}
	}
	for _, p := range [][4]float64{{-.01, 0, 1, 1}, {0, 0, 1.01, 1}, {0, -65537, 0, 1}, {1, 0, 0, math.Inf(1)}, {math.NaN(), 0, 0, 0}} {
		if _, err := NewBezier(p[0], p[1], p[2], p[3]); err != ErrRange {
			t.Fatal(p, err)
		}
	}
	if _, err := Ease().At(math.NaN()); err != ErrRange {
		t.Fatal(err)
	}
}

func TestTransition(t *testing.T) {
	v, err := NewTransition(10)
	check(t, err)
	sample := func(now, want float64, moving bool, reduced ...bool) {
		t.Helper()
		if got, active, err := v.Sample(now, reduced...); err != nil || got != want || active != moving {
			t.Fatal(now, got, active, err)
		}
	}
	sample(0, 10, false)
	check(t, v.Retarget(1, 30, 2, Linear()))
	sample(1.5, 15, true)
	check(t, v.Retarget(1.5, 30, 2, Linear()))
	sample(2, 20, true)
	check(t, v.Retarget(2, 0, 1, Linear()))
	sample(2, 20, true)
	sample(2.5, 10, true)
	sample(3, 0, false)
	sample(2, 0, false)
	check(t, v.Retarget(4, 10, .5))
	sample(4, 0, true)
	sample(4.1, 10, false, true)
	sample(4.2, 10, false, false)
	check(t, v.Retarget(5, -5, 0))
	sample(5, -5, false)

	var zero Transition
	check(t, zero.Retarget(1, 1, 2))
	want, err := Ease().At(.5)
	check(t, err)
	if value, active, err := zero.Sample(2); err != nil || !active || value != want {
		t.Fatal(value, active, err)
	}
}

func TestMotionInvalid(t *testing.T) {
	var v Transition
	check(t, v.Retarget(1, 10, 2))
	before := v
	for _, bad := range []float64{math.Inf(1), math.NaN(), 1e101} {
		if _, err := NewTransition(bad); err != ErrRange || v.Retarget(1, bad, 2) != ErrRange {
			t.Fatal(bad, err)
		}
	}
	for _, bad := range []float64{-1, math.NaN(), math.Inf(1)} {
		if _, _, err := v.Sample(bad, true); err != ErrRange || v.Retarget(bad, 20, 1) != ErrRange || v.Retarget(0, 20, bad) != ErrRange {
			t.Fatal(bad, err)
		}
	}
	if _, _, err := v.Sample(2, true, true); err != ErrRange || v.Retarget(2, 1, 1, Linear(), Ease()) != ErrRange || v != before {
		t.Fatal(v, err)
	}
}

type frameProbe struct {
	frames []FrameInfo
	rates  []int
	ticks  int
}

func (p *frameProbe) Tick() Action { p.ticks++; return Ignore }
func (p *frameProbe) Event(e Event) Action {
	if e.Kind == Key && e.Rune == 'q' {
		return Quit
	}
	return Redraw
}

func (p *frameProbe) Draw(ui *Surface) error {
	info, ok := ui.FrameInfo()
	if !ok || info.Seconds < 0 || math.IsNaN(info.Seconds) || math.IsInf(info.Seconds, 0) {
		return errors.New("invalid frame clock")
	}
	if err := ui.Clear(0); err != nil {
		return err
	}
	alias := *ui
	for _, fps := range p.rates {
		accepted, err := alias.RequestFrame(fps)
		if err != nil {
			return err
		}
		if accepted != (info.Focused && !info.ReducedMotion) {
			return errors.New("unexpected frame acceptance")
		}
	}
	if again, ok := alias.FrameInfo(); !ok || again != info {
		return errors.New("frame info changed during Draw")
	}
	p.frames = append(p.frames, info)
	return nil
}

func TestScreenFrames(t *testing.T) {
	p := &frameProbe{rates: []int{1, 60, 30}}
	s, err := NewTestScreen(p, 8, 2, Options{})
	check(t, err)
	defer s.Close()
	step := func(d time.Duration, want bool) {
		t.Helper()
		_, got, err := s.Step(d)
		if got != want || err != nil {
			t.Fatal(d, got, err)
		}
		if _, ok := s.ui.FrameInfo(); ok {
			t.Fatal("frame after draw")
		}
		if _, err := s.ui.RequestFrame(60); err != ErrNoFrame {
			t.Fatal(err)
		}
	}
	step(0, true)
	p.rates = nil
	step(16666666, false)
	step(1, true)
	step(time.Second, false)
	if p.frames[0] != (FrameInfo{Focused: true}) || p.frames[1].Seconds != .016666667 {
		t.Fatal(p.frames)
	}
	p.rates = []int{10}
	_, err = s.Dispatch(Event{Kind: Key, Code: Enter})
	check(t, err)
	step(0, true)
	step(50*time.Millisecond, false)
	// An early resize replaces the outstanding frame.
	check(t, s.Resize(9, 2))
	step(0, true)
	step(50*time.Millisecond, false)
	step(50*time.Millisecond, true)

	_, err = s.Dispatch(Event{Kind: Focus})
	check(t, err)
	step(0, true)
	step(time.Second, false)
	blur := p.frames[len(p.frames)-1]
	_, err = s.Dispatch(Event{Kind: Focus, Focused: true})
	check(t, err)
	step(0, true)
	focus := p.frames[len(p.frames)-1]
	if blur.Focused || !focus.Focused || math.Abs(focus.Seconds-blur.Seconds-1) > 1e-12 {
		t.Fatal(blur, focus)
	}
	check(t, s.SetReducedMotion(true))
	step(0, true)
	if !p.frames[len(p.frames)-1].ReducedMotion {
		t.Fatal(p.frames)
	}
	step(time.Second, false)
	check(t, s.SetReducedMotion(false))
	step(0, true)
	step(100*time.Millisecond, true)
}

func TestFramesIndependentOfTicks(t *testing.T) {
	p := &frameProbe{rates: []int{20}}
	s, err := NewTestScreen(p, 8, 2, Options{TickInterval: 100 * time.Millisecond})
	check(t, err)
	defer s.Close()
	_, _, err = s.Step(0)
	check(t, err)
	p.rates = nil
	_, _, err = s.Step(50 * time.Millisecond)
	check(t, err)
	if p.ticks != 1 || len(p.frames) != 2 {
		t.Fatal(p)
	}
	_, _, err = s.Step(50 * time.Millisecond)
	check(t, err)
	if p.ticks != 2 || len(p.frames) != 2 {
		t.Fatal(p)
	}
}

func TestFrameValidation(t *testing.T) {
	ui := surface(t)
	if _, ok := ui.FrameInfo(); ok {
		t.Fatal("standalone frame")
	}
	if ok, err := ui.RequestFrame(60); ok || err != ErrNoFrame {
		t.Fatal(ok, err)
	}
	for _, fps := range []int{-1, 0, 241, math.MaxInt} {
		if ok, err := ui.RequestFrame(fps); ok || err != ErrRange {
			t.Fatal(fps, ok, err)
		}
	}
	check(t, ui.Close())
	if _, ok := ui.FrameInfo(); ok {
		t.Fatal("closed frame")
	}
	if ok, err := ui.RequestFrame(1); ok || err != ErrClosed {
		t.Fatal(ok, err)
	}
	s, err := NewTestScreen(&frameProbe{rates: []int{60, 0}}, 8, 2, Options{})
	check(t, err)
	defer s.Close()
	if _, _, err := s.Step(0); err != ErrRange || !s.Finished() {
		t.Fatal(err)
	}
	if _, ok := s.ui.FrameInfo(); ok {
		t.Fatal("frame after failed draw")
	}
}

func BenchmarkTransition(b *testing.B) {
	var v Transition
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		now := float64(i)
		if err := v.Retarget(now, float64(i%2), 1, EaseOut()); err != nil {
			b.Fatal(err)
		}
		if _, _, err := v.Sample(now + .5); err != nil {
			b.Fatal(err)
		}
	}
}

type pacedProbe struct {
	frameProbe
	fps, reads, wakes int
	text              string
}

func (p *pacedProbe) MaxRedrawFPS() int { p.reads++; return p.fps }
func (p *pacedProbe) Wake() Action      { p.wakes++; return Redraw }

func (p *pacedProbe) Event(e Event) Action {
	action := p.frameProbe.Event(e)
	if action == Redraw && e.Kind == Key && e.Code == Char {
		p.text += string(e.Rune)
	}
	return action
}

func (p *pacedProbe) Draw(s *Surface) error {
	if err := p.frameProbe.Draw(s); err != nil {
		return err
	}
	_, err := s.Text(0, 0, p.text, Style{})
	return err
}

func TestScreenRedrawLimit(t *testing.T) {
	p := &pacedProbe{fps: 30}
	s, err := NewTestScreen(p, 5, 1, Options{TickInterval: time.Millisecond})
	check(t, err)
	defer s.Close()
	p.fps = 0 // The setting is read once.
	wantStep(t, s, 0, true, true)
	check(t, s.Feed([]byte("ab")))
	wantStep(t, s, 33*time.Millisecond, false, false)
	check(t, s.Feed([]byte("c")))
	_, err = s.Wake()
	check(t, err)
	wantStep(t, s, 333333*time.Nanosecond, false, false)
	wantGrid(t, s, "     ")
	if p.text != "abc" || p.wakes != 1 || p.ticks != 2 || p.reads != 1 {
		t.Fatal(p)
	}
	wantStep(t, s, time.Nanosecond, true, true)
	wantGrid(t, s, "abc  ")
	wantStep(t, s, time.Second, false, false) // No automatic redraw.
	check(t, s.Feed([]byte("d")))
	wantStep(t, s, 0, true, true)
	check(t, s.Feed([]byte("eq")))
	if !s.Finished() || p.text != "abcde" {
		t.Fatal(p)
	}
	wantStep(t, s, time.Second, false, false)
}

type pacedTicker struct{ pacedProbe }

func (p *pacedTicker) Tick() Action { p.ticks++; return Redraw }

func TestScreenRedrawLimitTick(t *testing.T) {
	p := new(pacedTicker)
	p.fps = 10
	s, err := NewTestScreen(p, 5, 1, Options{TickInterval: 10 * time.Millisecond})
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	wantStep(t, s, 99*time.Millisecond, false, false)
	wantStep(t, s, time.Millisecond, true, false)
	if p.ticks != 2 {
		t.Fatal(p.ticks)
	}
}

func TestScreenRedrawLimitMotion(t *testing.T) {
	p := &pacedProbe{fps: 10}
	p.rates = []int{240}
	s, err := NewTestScreen(p, 5, 1, Options{})
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	wantStep(t, s, 99*time.Millisecond, false, false)
	p.rates = []int{5}
	wantStep(t, s, time.Millisecond, true, false)
	wantStep(t, s, 100*time.Millisecond, false, false)
	// A slower continuation can still be replaced by fresh input.
	check(t, s.Feed([]byte("z")))
	p.rates = nil
	wantStep(t, s, 0, true, true)
	wantStep(t, s, 100*time.Millisecond, false, false)
}

func TestRedrawLimitRange(t *testing.T) {
	for _, fps := range []int{-1, 241, 1 << 30} {
		p := &pacedProbe{fps: fps}
		if _, err := NewTestScreen(p, 5, 1, Options{}); err != ErrRange {
			t.Fatal(fps, err)
		}
		if err := Run(p, Options{}); err != ErrRange {
			t.Fatal(fps, err)
		}
	}
	for _, fps := range []int{0, 240} {
		s, err := NewTestScreen(&pacedProbe{fps: fps}, 5, 1, Options{})
		check(t, err)
		wantStep(t, s, 0, true, true)
		check(t, s.Feed([]byte("z")))
		wantStep(t, s, 0, fps == 0, fps == 0)
		check(t, s.Close())
	}
}

func TestScreenRedrawLimitResizeAndFocus(t *testing.T) {
	p := &pacedProbe{fps: 1, text: "x"}
	s, err := NewTestScreen(p, 5, 1, Options{})
	check(t, err)
	defer s.Close()
	wantStep(t, s, 0, true, true)
	check(t, s.Resize(6, 1))
	wantStep(t, s, 0, true, true)
	check(t, s.Resize(6, 1))
	_, err = s.Wake()
	check(t, err)
	wantStep(t, s, 0, false, false)
	check(t, s.Feed([]byte("\x1b[O")))
	wantStep(t, s, 0, true, false)
	_, err = s.Dispatch(Event{Kind: Focus})
	check(t, err)
	wantStep(t, s, 0, false, false)
	_, err = s.Dispatch(Event{Kind: Focus, Focused: true})
	check(t, err)
	wantStep(t, s, 0, true, true)
	if len(p.frames) != 4 || p.frames[2].Focused || !p.frames[3].Focused {
		t.Fatal(p.frames)
	}
}
