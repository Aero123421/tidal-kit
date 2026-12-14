//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"strings"
	"testing"
)

func TestPaneMap(t *testing.T) {
	m := PaneMap{Area: Rect{3, 2, 10, 5}, Width: 40, Height: 50}
	e := Event{Kind: Mouse, X: 5, Y: 3}
	if x, y, ok := m.Pointer(e); !ok || x != 10 || y != 15 {
		t.Fatal(x, y, ok)
	}
	p := MousePixels{41, 57, 8, 16}
	x, y, ok := m.Pointer(e, p)
	if !ok || x != 8.75 || y != 15.9375 {
		t.Fatal(x, y, ok)
	}
	cx, cy := e.MousePosition(p)
	if a, b, ok := m.Project(x, y); !ok || a != cx || b != cy {
		t.Fatal(a, b, ok)
	}
	if a, b, ok := m.Unproject(cx, cy); !ok || a != x || b != y {
		t.Fatal(a, b, ok)
	}
	if x, y, ok := m.Unproject(3, 2, MapInside); !ok || x != 0 || y != 0 {
		t.Fatal(x, y, ok)
	}
	for _, edge := range [][2]float64{{13, 2}, {3, 7}, {2.9, 6}, {5, 1.9}} {
		if _, _, ok := m.Unproject(edge[0], edge[1], MapInside); ok {
			t.Fatal(edge)
		}
	}
	e.X, e.Y = 1, 7
	if _, _, ok := m.Pointer(e); ok {
		t.Fatal("out-of-pane hit")
	}
	if x, y, ok := m.PointerMode(e, MapFree); !ok || x != -6 || y != 55 {
		t.Fatal(x, y, ok)
	}
	if x, y, ok := m.PointerMode(e, MapClamp); !ok || x != 0 || int(y) != 49 {
		t.Fatal(x, y, ok)
	}
}

func TestPaneMapValidation(t *testing.T) {
	m := PaneMap{Rect{MaxAxis - 1, MaxAxis - 1, 1, 1}, 65535, 65535}
	if x, y, ok := m.Project(65535, 65535); !ok || x != MaxAxis || y != MaxAxis {
		t.Fatal(x, y, ok)
	}
	for _, bad := range []PaneMap{{}, {Rect{-1, 0, 4, 4}, 2, 2}, {Rect{MaxAxis, 0, 1, 1}, 3, 4}, {m.Area, 65536, 1}, {m.Area, 1, math.MaxInt}} {
		if _, _, ok := bad.Project(0, 0); ok {
			t.Fatal(bad)
		}
	}
	for _, v := range []float64{math.NaN(), math.Inf(1), 1<<40 + 1, -1<<40 - 1} {
		if _, _, ok := m.Project(v, 0); ok {
			t.Fatal(v)
		}
		if _, _, ok := m.Unproject(0, v, MapClamp); ok {
			t.Fatal(v)
		}
	}
	for _, modes := range [][]MapMode{{MapFree, MapInside}, {3}} {
		if _, _, ok := m.Unproject(0, 0, modes...); ok {
			t.Fatal(modes)
		}
	}
	if _, _, ok := m.PointerMode(Event{Kind: Key}, MapFree); ok {
		t.Fatal("projected keyboard event")
	}
	for _, samples := range [][]MousePixels{{{}, {}}, {{10, 0, 8, 16}}, {{0, 0, 0, 16}}} {
		if _, _, ok := m.PointerMode(Event{Kind: Mouse}, MapFree, samples...); ok {
			t.Fatal(samples)
		}
	}
}

func sliderEvent(t *testing.T, s *Slider, e Event, want SliderResult, value int, pixels ...MousePixels) {
	t.Helper()
	got, err := s.Handle(e, pixels...)
	if err != nil || got != want || s.Value() != value {
		t.Fatalf("%+v got result %d value %d err %v, want %d %d", e, got, s.Value(), err, want, value)
	}
}

func TestSliderKeys(t *testing.T) {
	s, err := NewSlider(101, 30)
	check(t, err)
	if s.Maximum() != 101 || s.Page() != 11 || s.Fraction() != 30.0/101 {
		t.Fatal(s)
	}
	original := s
	for _, item := range []struct {
		key   KeyCode
		mods  Modifiers
		value int
	}{
		{Right, 0, 31}, {Up, Shift, 42}, {Left, Shift, 31}, {Down, 0, 30},
		{End, 0, 101}, {PageDown, 0, 90}, {Home, 0, 0}, {PageUp, 0, 11},
	} {
		sliderEvent(t, &s, Event{Kind: Key, Code: item.key, Mods: item.mods}, SliderChanged, item.value)
	}
	if original.Value() != 30 || s.Cancel() != SliderIgnored {
		t.Fatal(original, s)
	}
}

func TestSliderTrack(t *testing.T) {
	ui := surface(t)
	s, err := NewSlider(100, 23, 5)
	check(t, err)
	if s.Page() != 5 {
		t.Fatal(s.Page())
	}
	// Visible track after clipping is [29,40).
	area := Rect{29, 2, 18, 1}
	result, err := s.Draw(ui, area, SplitColumns, true, DefaultTheme())
	if err != nil || result != SliderIgnored {
		t.Fatal(result, err)
	}
	if frame, err := ui.Snapshot(); err != nil || strings.TrimSpace(frame) == "" {
		t.Fatal(frame, err)
	}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 34, Y: 2}
	sliderEvent(t, &s, press, SliderPreview, 50)
	if !s.Dragging() {
		t.Fatal("missing capture")
	}
	if r, err := s.Draw(ui, area, SplitColumns, false, DefaultTheme()); err != nil || r != SliderIgnored || !s.Dragging() {
		t.Fatal(r, err)
	}
	sliderEvent(t, &s, Event{Kind: Key, Code: End}, SliderIgnored, 50)
	sliderEvent(t, &s, Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 50, Y: 6}, SliderPreview, 100)
	sliderEvent(t, &s, Event{Kind: Mouse, Button: MouseLeft, Action: Release, X: 0, Y: 6}, SliderChanged, 0)
	if s.Dragging() {
		t.Fatal("capture after release")
	}
	sliderEvent(t, &s, Event{Kind: Mouse, Button: WheelUp, X: 40, Y: 2}, SliderIgnored, 0)
	sliderEvent(t, &s, Event{Kind: Mouse, Button: WheelRight, X: 31, Y: 2}, SliderChanged, 1)
	sliderEvent(t, &s, press, SliderPreview, 50)
	vertical := Rect{2, 1, 1, 6}
	if r, err := s.Sync(vertical, SplitRows); err != nil || r != SliderCancelled || s.Value() != 1 {
		t.Fatal(r, err, s.Value())
	}
	sliderEvent(t, &s, Event{Kind: Mouse, X: 2, Y: 1}, SliderPreview, 100)
	sliderEvent(t, &s, Event{Kind: Mouse, X: 2, Y: 6, Action: Release}, SliderChanged, 0)
	top := Event{Kind: Mouse, X: 2, Y: 1}
	sliderEvent(t, &s, top, SliderPreview, 100)
	check(t, ui.Resize(2, 3))
	if r, err := s.Draw(ui, vertical, SplitRows, true, DefaultTheme()); err != nil || r != SliderCancelled || s.Dragging() {
		t.Fatal(r, err, s)
	}
	sliderEvent(t, &s, top, SliderIgnored, 0)
}

func TestSliderPixelsAndRollback(t *testing.T) {
	s, err := NewSlider(87, 10)
	check(t, err)
	_, err = s.Sync(Rect{4, 1, 11, 1}, SplitColumns)
	check(t, err)
	press := Event{Kind: Mouse, X: 9, Y: 1}
	sample := MousePixels{73, 17, 8, 16}
	for _, e := range []Event{{Kind: Focus}, {Kind: Key, Code: Escape}} {
		sliderEvent(t, &s, press, SliderPreview, 41, sample)
		sliderEvent(t, &s, e, SliderCancelled, 10)
	}
	sliderEvent(t, &s, press, SliderPreview, 41, sample)
	sliderEvent(t, &s, Event{Kind: Mouse, X: 9, Y: 1, Action: Move}, SliderCancelled, 10, MousePixels{90, 17, 10, 16})
	sliderEvent(t, &s, press, SliderPreview, 41, sample)
	if s.Cancel() != SliderCancelled || s.Value() != 10 || s.Dragging() {
		t.Fatal(s)
	}
	sliderEvent(t, &s, press, SliderPreview, 41, sample)
	check(t, s.Set(45))
	if s.Dragging() || s.Value() != 45 {
		t.Fatal(s)
	}
	// Releasing on the same thumb cell must not round 45 to 44.
	sliderEvent(t, &s, press, SliderPreview, 45)
	press.Action = Release
	sliderEvent(t, &s, press, SliderChanged, 45)
}

func TestSliderValidation(t *testing.T) {
	for _, args := range [][]int{{0, 0}, {-1, 0}, {10, -1}, {10, 11}, {10, 1, -1}, {10, 1, 11}, {10, 1, 1, 1}, {10, math.MaxInt}} {
		if _, err := NewSlider(args[0], args[1], args[2:]...); err != ErrRange {
			t.Fatal(args, err)
		}
	}
	var zero Slider
	if zero.Set(0) != ErrRange || zero.Fraction() != 0 {
		t.Fatal(zero)
	}
	ui := surface(t)
	s, err := NewSlider(math.MaxInt32, math.MaxInt32, 0)
	check(t, err)
	before := s
	if s.Page() != 214748365 || s.Set(-1) != ErrRange {
		t.Fatal(s)
	}
	for _, r := range []Rect{{X: -1}, {MaxAxis, 0, 1, 1}, {0, 0, 1025, 1024}} {
		if _, err := s.Sync(r, SplitColumns); err != ErrRange {
			t.Fatal(r, err)
		}
	}
	if _, err := s.Sync(ui.Area(), 2); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := s.Draw(ui, ui.Area(), SplitRows, true, Theme{Muted: 1 << 24}); err != ErrRange {
		t.Fatal(err)
	}
	check(t, ui.Close())
	if _, err := s.Draw(ui, Rect{}, SplitRows, false, DefaultTheme()); err != ErrClosed {
		t.Fatal(err)
	}
	if _, err := s.Handle(Event{Kind: Key}, MousePixels{0, 0, 8, 16}); err != ErrRange {
		t.Fatal(err)
	}
	if s != before {
		t.Fatal("invalid operations changed slider")
	}
}

func BenchmarkSliderAndPaneMap(b *testing.B) {
	ui, err := New(40, 8)
	if err != nil {
		b.Fatal(err)
	}
	defer ui.Close()
	m := PaneMap{Rect{4, 2, 32, 1}, 256, 16}
	s, err := NewSlider(255, 0)
	if err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := s.Draw(ui, m.Area, SplitColumns, true, DefaultTheme()); err != nil {
			b.Fatal(err)
		}
		e := Event{Kind: Mouse, X: 4 + i%32, Y: 2}
		p := MousePixels{e.X*8 + 1, 32, 8, 16}
		if _, _, ok := m.Pointer(e, p); !ok {
			b.Fatal("miss")
		}
		if _, err := s.Handle(e, p); err != nil {
			b.Fatal(err)
		}
		s.Cancel()
	}
}

func gestureStep(t *testing.T, g *Gesture, e Event, ms uint64, want GestureResult, p ...MousePixels) {
	t.Helper()
	if got, err := g.Handle(e, ms, p...); err != nil || got != want {
		t.Fatalf("event %+v at %d ms: got %d, %v, want %d", e, ms, got, err, want)
	}
}

func TestGestureClicks(t *testing.T) {
	var g Gesture
	area := Rect{2, 3, 8, 1}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 2, Y: 3}
	release := press
	release.Action, release.Button = Release, MouseNone
	gestureStep(t, &g, press, 0, GestureIgnored)
	if result, err := g.Sync(area); err != nil || result != GestureIgnored {
		t.Fatal(result, err)
	}
	click := func(ms uint64, want int) {
		t.Helper()
		gestureStep(t, &g, press, ms, GesturePressed)
		if !g.Held() || g.Dragging() || g.Clicks() != want {
			t.Fatal(g)
		}
		if result, err := g.Sync(area); err != nil || result != GestureIgnored {
			t.Fatal(result, err)
		}
		gestureStep(t, &g, release, ms+10, GestureClicked)
		if g.Held() || g.Dragging() || g.Clicks() != want {
			t.Fatal(g)
		}
	}
	click(0, 1)
	click(410, 2) // Exactly 400 ms since the previous release.
	click(420, 3)
	click(430, 1)
	click(841, 1)
	click(840, 1) // The clock moved backwards.
	press.Mods = Shift
	click(855, 1)
	click(870, 2)
	press.X, release.X = 3, 3
	click(885, 1)
	if g.Cancel() != GestureIgnored || g.Clicks() != 0 {
		t.Fatal(g)
	}
	click(900, 1)

	g = NewGesture(0, 0)
	_, err := g.Sync(area)
	check(t, err)
	click(10, 1)
	click(20, 1) // Even an immediate repeat is a new sequence.

	g = NewGesture(math.MaxUint32, math.MaxUint16)
	_, err = g.Sync(area)
	check(t, err)
	click(math.MaxUint64-math.MaxUint32-20, 1)
	click(math.MaxUint64-10, 2)
	click(0, 1)
}

func TestGestureDragAndPixels(t *testing.T) {
	var g Gesture
	_, err := g.Sync(Rect{2, 3, 1, 1})
	check(t, err)
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 2, Y: 3}
	move, release := press, press
	move.Action, release.Action = Move, Release
	start, near, far := MousePixels{17, 50, 8, 16}, MousePixels{20, 53, 8, 16}, MousePixels{21, 50, 8, 16}
	gestureStep(t, &g, press, 0, GesturePressed, start)
	gestureStep(t, &g, move, 1, GestureIgnored, near)
	gestureStep(t, &g, release, 2, GestureClicked, near)
	gestureStep(t, &g, press, 3, GesturePressed, far)
	if g.Clicks() != 1 {
		t.Fatal("repeat measured from release instead of press")
	}
	gestureStep(t, &g, move, 4, GestureDragged, start)
	gestureStep(t, &g, move, 5, GestureDragged, far)
	if !g.Held() || !g.Dragging() || g.Clicks() != 0 {
		t.Fatal(g)
	}
	gestureStep(t, &g, release, 6, GestureReleased, far)
	if g.Held() || g.Dragging() || g.Clicks() != 0 {
		t.Fatal(g)
	}
	gestureStep(t, &g, press, 7, GesturePressed)
	release.X++ // The only movement arrives on release, outside the target.
	gestureStep(t, &g, release, 8, GestureReleased)

	g = NewGesture(100, 0)
	_, err = g.Sync(Rect{2, 3, 1, 1})
	check(t, err)
	gestureStep(t, &g, press, 10, GesturePressed, start)
	gestureStep(t, &g, move, 11, GestureDragged, MousePixels{17, 51, 8, 16})
	if g.Cancel() != GestureCancelled || g.Held() || g.Dragging() {
		t.Fatal(g)
	}
}

func TestGestureInterruptions(t *testing.T) {
	var g Gesture
	area := Rect{2, 3, 8, 1}
	_, err := g.Sync(area)
	check(t, err)
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 2, Y: 3}
	pixels := MousePixels{17, 50, 8, 16}
	gestureStep(t, &g, press, 1, GesturePressed, pixels)
	gestureStep(t, &g, Event{Kind: Focus, Focused: true}, 2, GestureIgnored)
	gestureStep(t, &g, Event{Kind: Mouse, Button: MouseRight, Action: Release}, 3, GestureIgnored)
	if !g.Held() {
		t.Fatal(g)
	}
	release := press
	release.Action = Release
	for _, e := range []Event{
		{Kind: Key, Code: Left}, {Kind: Focus}, {Kind: PasteBegin}, press, release,
		{Kind: Mouse, Button: MouseNone, Action: Move},
	} {
		clone := g
		gestureStep(t, &clone, e, 4, GestureCancelled)
		if clone.Held() || clone.Dragging() || clone.Clicks() != 0 {
			t.Fatal(clone)
		}
		gestureStep(t, &clone, release, 5, GestureIgnored, pixels)
	}
	changed := g
	gestureStep(t, &changed, release, 6, GestureCancelled, MousePixels{34, 50, 16, 16})
	if result, err := g.Sync(Rect{}); err != nil || result != GestureCancelled || g.Held() {
		t.Fatal(result, err)
	}
	gestureStep(t, &g, press, 7, GestureIgnored, pixels)
}

func TestGestureValidation(t *testing.T) {
	var g Gesture
	_, err := g.Sync(Rect{0, 0, 4, 1})
	check(t, err)
	e := Event{Kind: Mouse, Action: Press, Button: MouseLeft}
	gestureStep(t, &g, e, 0, GesturePressed)
	before := g
	for _, area := range []Rect{{X: -1}, {MaxAxis, 0, 1, 1}, {0, 0, 1025, 1024}} {
		if got, err := g.Sync(area); err != ErrRange || got != GestureIgnored {
			t.Fatal(got, err)
		}
	}
	for _, pixels := range [][]MousePixels{{{}, {}}, {{9, 0, 8, 16}}, {{0, 0, 65536, 16}}} {
		if got, err := g.Handle(e, 0, pixels...); err != ErrRange || got != GestureIgnored {
			t.Fatal(got, err)
		}
	}
	if _, err := g.Handle(Event{}, 0); err != ErrRange {
		t.Fatal(err)
	}
	if g != before {
		t.Fatal("invalid input changed gesture")
	}
	var absent *Gesture
	if _, err := absent.Handle(e, 0); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := absent.Sync(Rect{}); err != ErrRange {
		t.Fatal(err)
	}
	if absent.Held() || absent.Dragging() || absent.Clicks() != 0 || absent.Cancel() != GestureIgnored {
		t.Fatal("nil gesture")
	}
}

func BenchmarkGesture(b *testing.B) {
	var g Gesture
	area := Rect{1, 0, 8, 1}
	e := Event{Kind: Mouse, Action: Press, Button: MouseLeft, X: 1}
	p := MousePixels{9, 0, 8, 16}
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		if _, err := g.Sync(area); err != nil {
			b.Fatal(err)
		}
		e.Action = Press
		if _, err := g.Handle(e, uint64(i), p); err != nil {
			b.Fatal(err)
		}
		e.Action = Release
		if _, err := g.Handle(e, uint64(i), p); err != nil {
			b.Fatal(err)
		}
	}
}
