//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"strings"
	"sync"
	"testing"
)

func newRouter(t *testing.T, capacity int) *FocusRouter {
	t.Helper()
	r, err := NewFocusRouter(capacity)
	check(t, err)
	t.Cleanup(func() { _ = r.Close() })
	return r
}

func route(t *testing.T, r *FocusRouter, e Event) FocusResult {
	t.Helper()
	got, err := r.Handle(e)
	check(t, err)
	return got
}

func TestFocusNavigationAndModalRestore(t *testing.T) {
	r, s := newRouter(t, 5), surface(t)
	base := []FocusRegion{
		{ID: 1, Area: Rect{0, 0, 4, 1}},
		{ID: 2, Area: Rect{0, 1, 4, 1}, Disabled: true},
		{ID: 3, Area: Rect{0, 2, 4, 1}},
		{ID: 4, Area: Rect{0, 3, 4, 1}},
	}
	id, err := r.Sync(s, base, false)
	check(t, err)
	if id != 1 || r.Set(2) != ErrRange {
		t.Fatal(id)
	}
	tab := Event{Kind: Key, Code: Tab}
	if got := route(t, r, tab); got.Focused != 3 || !got.Consumed || got.Target != 0 {
		t.Fatal(got)
	}
	tab.Mods = Ctrl
	if got := route(t, r, tab); got.Target != 3 || got.Consumed {
		t.Fatal(got)
	}
	tab.Mods = Shift
	if route(t, r, tab).Focused != 1 || route(t, r, tab).Focused != 4 {
		t.Fatal("reverse tab did not wrap")
	}
	check(t, r.Set(3))
	dialog := append(base, FocusRegion{ID: 5, Modal: true, Area: Rect{10, 3, 5, 1}})
	id, err = r.Sync(s, dialog, true)
	check(t, err)
	if id != 5 || r.Set(3) != ErrRange {
		t.Fatal(id)
	}
	if _, ok, err := r.Bounds(1); ok || err != nil {
		t.Fatal(ok, err)
	}
	if got := route(t, r, Event{Kind: Mouse, Button: MouseLeft, Action: Press}); got.Target != 0 || !got.Consumed {
		t.Fatal(got)
	}
	if got := route(t, r, Event{Kind: Key, Code: Enter}); got.Target != 5 || !got.Consumed {
		t.Fatal(got)
	}
	id, err = r.Sync(s, nil, true)
	check(t, err)
	if id != 0 || !route(t, r, tab).Consumed {
		t.Fatal("empty modal leaked input")
	}
	id, err = r.Sync(s, base, false)
	check(t, err)
	if id != 3 {
		t.Fatalf("restored %d", id)
	}
	if id, err = r.Sync(s, nil, false); err != nil || id != 0 || route(t, r, tab).Target != 0 {
		t.Fatal("empty frame leaked input", id, err)
	}
	if id, err = r.Sync(s, base, false); err != nil || id != 3 {
		t.Fatal("lost focus after empty frame", id, err)
	}
}

func TestFocusCaptureAndClipping(t *testing.T) {
	r, s := newRouter(t, 3), surface(t)
	base := []FocusRegion{
		{ID: 1, Area: s.Area()},
		{ID: 2, Area: Rect{38, 5, 9, 20}, Capture: true},
		{ID: 3, Area: Rect{38, 5, 1, 1}, Disabled: true},
	}
	_, err := r.Sync(s, base, false)
	check(t, err)
	if area, ok, err := r.Bounds(2); err != nil || !ok || area != (Rect{38, 5, 2, 3}) {
		t.Fatal(area, ok, err)
	}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 38, Y: 5}
	if got := route(t, r, press); got.Target != 0 {
		t.Fatal("click through disabled region", got)
	}
	press.X++
	if got := route(t, r, press); got.Target != 2 || !got.Inside || !got.Consumed || got.X != 1 || got.Y != 0 || got.Captured != 2 {
		t.Fatal(got)
	}
	drag := Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 0, Y: 20}
	if got := route(t, r, drag); got.Target != 2 || got.Inside || got.X != 0 || got.Y != 2 || got.Captured != 2 {
		t.Fatal(got)
	}
	drag.Action = Release
	if got := route(t, r, drag); got.Target != 2 || got.Captured != 0 {
		t.Fatal(got)
	}
	route(t, r, press)
	if got := route(t, r, Event{Kind: Focus}); got.Captured != 0 {
		t.Fatal(got)
	}
	route(t, r, press)
	check(t, s.Resize(10, 4))
	id, err := r.Sync(s, base, false)
	check(t, err)
	if id != 0 || route(t, r, drag).Target != 0 {
		t.Fatal("stale capture")
	}
	if got := route(t, r, Event{Kind: Key, Code: Enter}); got.Target != 0 || !got.Consumed || got.Activated != 0 {
		t.Fatal("resize redirected Enter", got)
	}
	if got := route(t, r, Event{Kind: Key, Code: Tab}); got.Focused != 1 {
		t.Fatal("Tab did not resume focus", got)
	}
	check(t, s.Resize(40, 8))
	if id, err := r.Sync(s, base, false); err != nil || id != 1 {
		t.Fatal("restored the old ID after explicit navigation", id, err)
	}
}

func TestFocusPasteOwnership(t *testing.T) {
	r, s := newRouter(t, 2), surface(t)
	_, err := r.Sync(s, []FocusRegion{{ID: 1, Area: Rect{0, 0, 5, 1}}, {ID: 2, Area: Rect{0, 1, 5, 1}}}, false)
	check(t, err)
	if route(t, r, Event{Kind: PasteBegin}).Target != 1 {
		t.Fatal("begin")
	}
	check(t, r.Set(2))
	check(t, r.Set(1))
	for _, e := range []Event{{Kind: PasteByte, Byte: 'x'}, {Kind: PasteEnd}} {
		if got := route(t, r, e); got.Target != 0 || !got.Consumed {
			t.Fatal(got)
		}
	}
	for _, e := range []Event{{Kind: PasteBegin}, {Kind: PasteByte, Byte: 'y'}, {Kind: PasteEnd}} {
		if got := route(t, r, e); got.Target != 1 {
			t.Fatal(got)
		}
	}
}

func TestFocusInvalidateUntilSync(t *testing.T) {
	r, s := newRouter(t, 2), surface(t)
	fields := []FocusRegion{{ID: 1, Area: Rect{0, 0, 4, 1}}, {ID: 2, Area: Rect{0, 1, 4, 1}, Capture: true}}
	enter := Event{Kind: Key, Code: Enter}
	check(t, r.Invalidate())
	if _, err := r.Handle(enter); err != ErrRange {
		t.Fatal("routing before Sync", err)
	}
	_, err := r.Sync(s, fields, false)
	check(t, err)
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, Y: 1}
	if got := route(t, r, press); got.Captured != 2 {
		t.Fatal(got)
	}
	alias := *r
	check(t, alias.Invalidate())
	check(t, r.Invalidate())
	for _, e := range []Event{enter, {Kind: Key, Code: Tab}, press, {Kind: PasteBegin}} {
		if got := route(t, r, e); got != (FocusResult{Consumed: true}) {
			t.Fatal("stale target", got)
		}
	}
	id, err := r.Sync(s, fields, false)
	check(t, err)
	if id != 2 {
		t.Fatal("lost preferred control", id)
	}
	for _, e := range []Event{{Kind: PasteEnd}, {Kind: Mouse, Button: MouseLeft, Action: Release, Y: 1}} {
		if got := route(t, r, e); got.Target != 0 || !got.Consumed {
			t.Fatal("continued stale gesture", got)
		}
	}
	if got := route(t, r, enter); got.Activated != 2 {
		t.Fatal("missing fresh confirmation", got)
	}
	check(t, r.Close())
	if err = alias.Invalidate(); err != ErrFocusClosed {
		t.Fatal("invalidation after Close", err)
	}
}

func TestFocusInvalidLayoutAndLifetime(t *testing.T) {
	for _, n := range []int{0, -1, 1025, math.MaxInt} {
		if _, err := NewFocusRouter(n); err != ErrRange {
			t.Fatal(n, err)
		}
	}
	r, s := newRouter(t, 2), surface(t)
	alias := *r
	valid := FocusRegion{ID: math.MaxUint32, Area: s.Area()}
	for _, regions := range [][]FocusRegion{
		{{ID: 0}}, {valid, valid}, {valid, {ID: 2}, {ID: 3}}, {{ID: 1, Area: Rect{Width: -1}}}, {{ID: 1, Modal: true}},
	} {
		id, err := alias.Sync(s, []FocusRegion{valid}, false)
		check(t, err)
		if id != valid.ID {
			t.Fatal(id)
		}
		if _, err := r.Handle(Event{Kind: Mouse, X: -1}); err != ErrRange {
			t.Fatal(err)
		}
		if current, err := r.Current(); err != nil || current != id {
			t.Fatal(current, err)
		}
		if _, err := r.Sync(s, regions, false); err != ErrRange {
			t.Fatal(regions, err)
		}
		if _, err := alias.Handle(Event{Kind: Key, Code: Tab}); err != ErrRange {
			t.Fatal("stale routing", err)
		}
	}
	if _, err := r.Sync(nil, nil, false); err != ErrClosed {
		t.Fatal(err)
	}
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < 50; i++ {
			if _, err := alias.Sync(s, []FocusRegion{valid}, false); err != nil && err != ErrFocusClosed {
				t.Error(err)
			}
		}
	}()
	check(t, r.Close())
	wg.Wait()
	check(t, alias.Close())
	if _, err := alias.Current(); err != ErrFocusClosed {
		t.Fatal(err)
	}
	if _, err := alias.Pressed(); err != ErrFocusClosed {
		t.Fatal(err)
	}
	if _, err := (*FocusRouter)(nil).Confirmed(); err != ErrFocusClosed {
		t.Fatal(err)
	}
	if err := (*FocusRouter)(nil).Set(1); err != ErrFocusClosed {
		t.Fatal(err)
	}
}

func TestFocusNeighbor(t *testing.T) {
	r, s := newRouter(t, 7), surface(t)
	regions := []FocusRegion{
		{ID: 1, Area: Rect{0, 0, 2, 1}, Capture: true},
		{ID: 2, Area: Rect{2, 0, 1, 1}}, // Covered by the disabled region.
		{ID: 3, Area: Rect{2, 0, 1, 1}, Disabled: true},
		{ID: 4, Area: Rect{3, 0, 1, 1}, PointerOnly: true},
		{ID: math.MaxUint32, Area: Rect{10, 0, 3, 1}},
	}
	_, err := r.Sync(s, regions, false)
	check(t, err)
	if got := route(t, r, Event{Kind: Key, Code: Right}); got.Target != 1 || got.Focused != 1 || got.Consumed {
		t.Fatal("arrow was intercepted", got)
	}
	route(t, r, Event{Kind: Mouse, Button: MouseLeft, Action: Press})
	if id, err := r.Neighbor(Right); err != nil || id != math.MaxUint32 {
		t.Fatal(id, err)
	}
	if id, err := r.Pressed(); err != nil || id != 1 {
		t.Fatal("query interrupted capture", id, err)
	}
	route(t, r, Event{Kind: Mouse, Button: MouseLeft, Action: Release})
	move := func(code KeyCode, want FocusID) {
		t.Helper()
		if id, err := r.MoveFocus(code); err != nil || id != want {
			t.Fatalf("MoveFocus(%d) = %d, %v, want %d", code, id, err, want)
		}
	}
	move(Tab, 0)
	move(KeyCode(math.MaxUint32), 0)
	move(Left, 0)
	if id, err := r.Confirmed(); err != nil || id != 1 {
		t.Fatal("miss cleared confirmation", id, err)
	}
	move(Right, math.MaxUint32)
	if id, err := r.Confirmed(); err != nil || id != 0 {
		t.Fatal("move retained confirmation", id, err)
	}
	move(Right, 0)
	if id, err := r.Current(); err != nil || id != math.MaxUint32 {
		t.Fatal(id, err)
	}

	dialog := append(regions, FocusRegion{ID: 5, Area: Rect{4, 0, 1, 1}, Modal: true},
		FocusRegion{ID: 6, Area: Rect{8, 0, 1, 1}, Modal: true})
	_, err = r.Sync(s, dialog, true)
	check(t, err)
	move(Left, 0)
	move(Right, 6)
	move(Right, 0)
	move(Left, 5)
	check(t, s.Resize(5, 2))
	if id, err := r.Sync(s, regions, false); err != nil || id != 0 {
		t.Fatal("expected clipped focus to be suspended", id, err)
	}
	move(Left, 0)
	check(t, s.Resize(40, 8))
	_, err = r.Sync(s, regions, false)
	check(t, err)
	move(Left, 1)
	check(t, r.Invalidate())
	move(Right, 0)
	if id, err := r.Neighbor(Right); err != nil || id != 0 {
		t.Fatal("stale layout", id, err)
	}
	alias := *r
	check(t, r.Close())
	if _, err := alias.MoveFocus(Left); err != ErrFocusClosed {
		t.Fatal(err)
	}
	if _, err := (*FocusRouter)(nil).Neighbor(Up); err != ErrFocusClosed {
		t.Fatal(err)
	}
}

func TestFocusNeighborRanking(t *testing.T) {
	r, s := newRouter(t, 6), surface(t)
	regions := []FocusRegion{
		{ID: 1, Area: Rect{17, 0, 8, 2}},
		{ID: 2, Area: Rect{26, 2, 1, 1}}, // Adjacent row, outside the column band.
		{ID: 3, Area: Rect{20, 7, 2, 1}}, // Centered, but farther down.
		{ID: 4, Area: Rect{17, 5, 1, 1}},
		{ID: 6, Area: Rect{22, 5, 1, 1}}, // Same center offset as 5, registered first.
		{ID: 5, Area: Rect{19, 5, 1, 1}},
	}
	_, err := r.Sync(s, regions, false)
	check(t, err)
	if id, err := r.Neighbor(Down); err != nil || id != 6 {
		t.Fatal(id, err)
	}
	// Clipping the right edge shifts the source center toward 5.
	check(t, s.Resize(23, 8))
	_, err = r.Sync(s, regions, false)
	check(t, err)
	if id, err := r.MoveFocus(Down); err != nil || id != 5 {
		t.Fatal(id, err)
	}
	if id, err := r.MoveFocus(Up); err != nil || id != 1 {
		t.Fatal(id, err)
	}
}

func TestFocusHit(t *testing.T) {
	r, s := newRouter(t, 3), surface(t)
	hit := func(x, y int, want FocusID) {
		t.Helper()
		if got, err := r.Hit(x, y); err != nil || got != want {
			t.Fatal(x, y, got, err)
		}
	}
	hit(0, 0, 0)
	regions := []FocusRegion{
		{ID: 1, Area: s.Area(), Capture: true},
		{ID: 2, Area: Rect{32, 5, 20, 2}},
		{ID: 3, Area: Rect{37, 5, 2, 1}, Disabled: true},
	}
	_, err := r.Sync(s, regions, false)
	check(t, err)
	if got := route(t, r, Event{Kind: Mouse, Button: MouseLeft, Action: Press}); got.Captured != 1 {
		t.Fatal(got)
	}
	hit(37, 5, 0)
	hit(39, 5, 2)
	hit(40, 5, 0)
	if id, err := r.Current(); err != nil || id != 1 {
		t.Fatal(id, err)
	}
	if got := route(t, r, Event{Kind: Mouse, Button: MouseLeft, Action: Move, X: 39, Y: 5}); got.Target != 1 || got.Captured != 1 {
		t.Fatal(got)
	}
	regions[1].Modal = true
	_, err = r.Sync(s, regions, true)
	check(t, err)
	hit(0, 0, 0)
	hit(37, 5, 2)
	check(t, s.Resize(30, 6))
	_, err = r.Sync(s, regions, true)
	check(t, err)
	hit(37, 5, 0)
	if _, err := r.Hit(-1, 0); err != ErrRange {
		t.Fatal(err)
	}
	check(t, r.Close())
	if _, err := r.Hit(0, 0); err != ErrFocusClosed {
		t.Fatal(err)
	}
}

func BenchmarkFocusMove(b *testing.B) {
	s, err := New(12, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	r, err := NewFocusRouter(2)
	if err != nil {
		b.Fatal(err)
	}
	defer r.Close()
	buttons := []FocusRegion{{ID: 1, Area: Rect{0, 0, 5, 1}}, {ID: 2, Area: Rect{6, 0, 6, 1}}}
	if _, err := r.Sync(s, buttons, false); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if id, err := r.MoveFocus([2]KeyCode{Right, Left}[i%2]); err != nil || id == 0 {
			b.Fatal(id, err)
		}
	}
}

func BenchmarkPopupHitAndPlace(b *testing.B) {
	s, err := New(80, 24)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	r, err := NewFocusRouter(1)
	if err != nil {
		b.Fatal(err)
	}
	defer r.Close()
	bounds, anchor := s.Area(), Rect{65, 19, 10, 1}
	if _, err := r.Sync(s, []FocusRegion{{ID: 1, Area: anchor}}, false); err != nil {
		b.Fatal(err)
	}
	opts := PopupOptions{Width: 20, Height: 6, Gap: 1}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if id, err := r.Hit(65+i%10, 19); id != 1 || err != nil {
			b.Fatal(id, err)
		}
		if _, ok, err := PlacePopup(bounds, anchor, opts); err != nil || !ok {
			b.Fatal(ok, err)
		}
	}
}

func TestFocusConfirmation(t *testing.T) {
	r, s := newRouter(t, 2), surface(t)
	regions := []FocusRegion{
		{ID: 1, Area: Rect{0, 0, 6, 1}, Capture: true},
		{ID: 2, Area: Rect{4, 0, 4, 1}},
	}
	syncLayout := func() {
		t.Helper()
		_, err := r.Sync(s, regions, false)
		check(t, err)
	}
	expect := func(held, confirmed FocusID) {
		t.Helper()
		if id, err := r.Pressed(); err != nil || id != held {
			t.Fatalf("Pressed = %d, want %d, err %v", id, held, err)
		}
		if id, err := r.Confirmed(); err != nil || id != confirmed {
			t.Fatalf("Confirmed = %d, want %d, err %v", id, confirmed, err)
		}
	}
	mouse := func(kind MouseAction, x int) FocusResult {
		t.Helper()
		return route(t, r, Event{Kind: Mouse, Button: MouseLeft, Action: kind, X: x})
	}
	syncLayout()
	expect(0, 0)
	if got := mouse(Press, 2); got.Activated != 1 || got.Captured != 1 {
		t.Fatal(got)
	}
	syncLayout()
	expect(1, 0)
	mouse(Move, 4) // Within the rectangle, but under a later control.
	expect(0, 0)
	mouse(Move, 3)
	expect(1, 0)
	if got := mouse(Release, 3); got.Activated != 0 {
		t.Fatal(got)
	}
	expect(0, 1)
	expect(0, 1) // Reads are idempotent.
	syncLayout()
	expect(0, 0)
	mouse(Press, 2)
	mouse(Release, 4)
	expect(0, 0)
	mouse(Press, 4)
	mouse(Release, 4)
	expect(0, 0) // The second control does not capture.
	for _, key := range []Event{{Kind: Key, Code: Enter}, {Kind: Key, Code: Char, Rune: ' '}} {
		if got := route(t, r, key); got.Activated != 2 {
			t.Fatal(got)
		}
		expect(0, 2)
		key.Mods = Shift
		route(t, r, key)
		expect(0, 0)
	}
	route(t, r, Event{Kind: Key, Code: Enter})
	check(t, r.Set(1))
	expect(0, 0)
	for _, interrupt := range []Event{{Kind: Focus}, {Kind: Key, Code: Left}, {Kind: PasteBegin}} {
		mouse(Press, 1)
		expect(1, 0)
		route(t, r, interrupt)
		expect(0, 0)
		mouse(Release, 1)
		expect(0, 0)
	}
	route(t, r, Event{Kind: PasteEnd})
	mouse(Press, 2)
	regions[1].Area.X = 2 // Cover the press point while leaving ID 1 eligible.
	syncLayout()
	expect(0, 0)
	mouse(Release, 1)
	expect(0, 0)
	regions[1].Area.X = 4
	syncLayout()
	mouse(Press, 2)
	regions[0].Area.X++
	syncLayout()
	expect(0, 0)
	mouse(Release, 2)
	expect(0, 0)
}

func TestFocusPointerOnly(t *testing.T) {
	r, s := newRouter(t, 3), surface(t)
	hint := FocusRegion{ID: 2, Area: Rect{38, 2, 10, 1}, PointerOnly: true, Capture: true}
	regions := []FocusRegion{hint, {ID: 1, Area: Rect{0, 0, 8, 1}}, {ID: 3, Area: Rect{0, 1, 8, 1}}}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 39, Y: 2}
	release := press
	release.Action = Release
	for _, tc := range []struct {
		layout      []FocusRegion
		owner, next FocusID
	}{{regions, 1, 3}, {regions[:1], 0, 0}} {
		owner := tc.owner
		syncLayout := func() {
			t.Helper()
			if id, err := r.Sync(s, tc.layout, false); err != nil || id != owner {
				t.Fatal(id, err)
			}
		}
		syncLayout()
		if id, err := r.Hit(39, 2); id != 2 || err != nil {
			t.Fatal(id, err)
		}
		if area, ok, err := r.Bounds(2); err != nil || !ok || area != (Rect{38, 2, 2, 1}) {
			t.Fatal(area, ok, err)
		}
		if err := r.Set(2); err != ErrRange {
			t.Fatal(err)
		}
		if got := route(t, r, press); got.Target != 2 || got.Captured != 2 || got.Focused != owner || got.Activated != 2 || got.X != 1 {
			t.Fatal(got)
		}
		syncLayout()
		if id, err := r.Pressed(); err != nil || id != 2 {
			t.Fatal(id, err)
		}
		drag := Event{Kind: Mouse, Button: MouseLeft, Action: Move}
		if got := route(t, r, drag); got.Target != 2 || got.Inside || got.Captured != 2 {
			t.Fatal(got)
		}
		drag.X, drag.Y = 38, 2
		route(t, r, drag)
		if got := route(t, r, release); got.Target != 2 || got.Captured != 0 || got.Focused != owner {
			t.Fatal(got)
		}
		if id, err := r.Confirmed(); id != 2 || err != nil {
			t.Fatal(id, err)
		}
		for _, e := range []Event{
			{Kind: Key, Rune: 'x'}, {Kind: Key, Code: Enter}, {Kind: Key, Rune: ' '},
			{Kind: PasteBegin}, {Kind: PasteByte, Byte: 'x'}, {Kind: PasteEnd},
		} {
			if got := route(t, r, e); got.Target != owner || got.Focused != owner || got.Activated == 2 {
				t.Fatal(got)
			}
			if id, err := r.Confirmed(); err != nil || id == 2 {
				t.Fatal(id, err)
			}
		}
		for _, mods := range []Modifiers{0, Shift} {
			for _, want := range []FocusID{tc.next, owner} {
				if got := route(t, r, Event{Kind: Key, Code: Tab, Mods: mods}); got.Focused != want {
					t.Fatal(got)
				}
			}
		}
	}
	regions[0].Capture = false
	if id, err := r.Sync(s, regions, false); err != nil || id != 1 {
		t.Fatal(id, err)
	}
	if got := route(t, r, press); got.Captured != 0 || got.Focused != 1 || got.Target != 2 {
		t.Fatal(got)
	}
	route(t, r, release)
	if id, err := r.Confirmed(); err != nil || id != 0 {
		t.Fatal(id, err)
	}
}

func TestFocusPointerOnlyCaptureLoss(t *testing.T) {
	r, s := newRouter(t, 4), surface(t)
	regions := []FocusRegion{
		{ID: 1, Area: Rect{0, 0, 8, 1}},
		{ID: 2, Area: Rect{0, 1, 8, 1}, Capture: true, PointerOnly: true},
		{ID: 3, Area: Rect{0, 2, 8, 1}},
	}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, Y: 1}
	release := press
	release.Action = Release
	begin := func() {
		t.Helper()
		_, err := r.Sync(s, regions, false)
		check(t, err)
		check(t, r.Set(1))
		if got := route(t, r, press); got.Captured != 2 {
			t.Fatal(got)
		}
	}
	cancelled := func() FocusResult {
		t.Helper()
		if id, err := r.Pressed(); err != nil || id != 0 {
			t.Fatal(id, err)
		}
		got := route(t, r, release)
		if got.Captured != 0 {
			t.Fatal(got)
		}
		if id, err := r.Confirmed(); err != nil || id != 0 {
			t.Fatal(id, err)
		}
		return got
	}

	begin()
	if got := route(t, r, Event{Kind: Mouse, Button: MouseNone, Action: Move}); got.Target != 1 || got.Captured != 0 || !got.Inside {
		t.Fatal("lost button should resume hover", got)
	}
	if got := cancelled(); !got.Consumed || got.Target != 0 {
		t.Fatalf("late release after lost button: %+v", got)
	}

	begin()
	check(t, r.Set(3))
	check(t, r.Set(1))
	cancelled()

	begin()
	if id, err := r.Sync(s, regions[1:], false); id != 3 || err != nil {
		t.Fatal(id, err)
	}
	cancelled()

	begin()
	dialog := append(regions, FocusRegion{ID: 4, Area: regions[1].Area, Modal: true, Capture: true})
	if id, err := r.Sync(s, dialog, true); id != 4 || err != nil {
		t.Fatal(id, err)
	}
	cancelled()
}

func TestFocusButtonCaption(t *testing.T) {
	r, s := newRouter(t, 4), surface(t)
	regions := []FocusRegion{
		{ID: 1, Area: Rect{0, 0, 12, 3}, Capture: true},
		{ID: 2, Area: Rect{39, 0, 8, 1}},
		// Cover only one cell of each double-width glyph, in paint order.
		{ID: 3, Area: Rect{5, 1, 1, 1}, Disabled: true},
		{ID: 4, Area: Rect{6, 1, 1, 1}, Disabled: true},
	}
	syncRegions := func(n int) {
		t.Helper()
		_, err := r.Sync(s, regions[:n], false)
		check(t, err)
	}
	expect := func(id FocusID, label string, want Caption) {
		t.Helper()
		if got, err := r.ButtonCaption(id, label); err != nil || got != want {
			t.Fatalf("caption %d %q = %v, %v, want %v", id, label, got, err, want)
		}
	}
	expect(1, "保存", CaptionHidden)
	syncRegions(2)
	expect(1, "保存", CaptionFull)
	expect(1, "", CaptionHidden)
	expect(1, "   ", CaptionHidden)
	expect(0, "Save", CaptionHidden)
	expect(2, "保存", CaptionHidden)
	expect(2, "Save", CaptionPartial)
	syncRegions(3)
	expect(1, "保存", CaptionPartial)
	expect(3, "X", CaptionHidden)
	syncRegions(4)
	// Exposed padding still receives Enter. Confirmation alone cannot tell
	// whether the user could read what the button does.
	route(t, r, Event{Kind: Key, Code: Enter})
	expect(1, "保存", CaptionHidden)
	if id, err := r.Confirmed(); err != nil || id != 1 {
		t.Fatalf("confirmation: %d %v", id, err)
	}
	for _, label := range []string{"\xff", strings.Repeat("x", MaxText+1)} {
		if got, err := r.ButtonCaption(1, label); got != CaptionHidden || err != ErrRange {
			t.Fatalf("invalid caption: %v %v", got, err)
		}
	}
	alias := *r
	check(t, r.Close())
	if got, err := alias.ButtonCaption(1, "保存"); got != CaptionHidden || err != ErrFocusClosed {
		t.Fatalf("closed caption: %v %v", got, err)
	}
}

func TestFocusButtonSurfaceLifetime(t *testing.T) {
	r, a, b := newRouter(t, 1), surface(t), surface(t)
	button := []FocusRegion{{ID: 1, Area: Rect{0, 0, 8, 1}, Capture: true}}
	syncButton := func(s *Surface) {
		t.Helper()
		_, err := r.Sync(s, button, false)
		check(t, err)
	}
	expect := func(want Caption, id FocusID) {
		t.Helper()
		if got, err := r.ButtonCaption(1, "Save"); err != nil || got != want {
			t.Fatalf("caption: %v, %v, want %v", got, err, want)
		}
		if got, err := r.Confirmed(); err != nil || got != id {
			t.Fatalf("confirmed: %v, %v, want %v", got, err, id)
		}
	}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 2}
	release := press
	release.Action = Release
	lateRelease := func() {
		t.Helper()
		if got := route(t, r, release); got.Target != 0 || !got.Consumed {
			t.Fatalf("late release: %+v", got)
		}
		expect(CaptionFull, 0)
	}
	syncButton(a)
	route(t, r, press)
	check(t, a.Resize(40, 8))
	route(t, r, release)
	expect(CaptionFull, 1)

	route(t, r, press)
	check(t, a.Resize(39, 8)) // The button still fits, but the layout is stale.
	expect(CaptionHidden, 0)
	check(t, a.Resize(40, 8))
	expect(CaptionHidden, 0)
	syncButton(a)
	lateRelease()

	route(t, r, press)
	syncButton(b) // Same size, ID and bounds on a different surface.
	lateRelease()
	route(t, r, press)
	route(t, r, release)
	expect(CaptionFull, 1)
	check(t, b.Close())
	expect(CaptionHidden, 0)
	if got := route(t, r, Event{Kind: Key, Code: Enter}); got.Target != 0 || !got.Consumed {
		t.Fatal(got)
	}
	syncButton(a)
	route(t, r, Event{Kind: Key, Code: Enter})
	expect(CaptionFull, 1)
}

// A terminal streams bracketed paste one byte at a time. Include routing
// as well as editing to catch allocations on either side of the handoff.
func BenchmarkFocusPaste(b *testing.B) {
	const size = 4096
	r, err := NewFocusRouter(1)
	if err != nil {
		b.Fatal(err)
	}
	defer r.Close()
	s, err := New(40, 5)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	if _, err := r.Sync(s, []FocusRegion{{ID: 1, Area: s.Area()}}, false); err != nil {
		b.Fatal(err)
	}
	a, err := NewTextArea("", size)
	if err != nil {
		b.Fatal(err)
	}
	defer a.Close()
	var parser Parser
	parser.Reset()
	paste := []byte("\x1b[200~" + strings.Repeat("x", size) + "\x1b[201~")
	send := func(e Event) {
		if got, err := r.Handle(e); err != nil || got.Target != 1 {
			b.Fatal(got, err)
		}
		result, err := a.Handle(e)
		if err != nil {
			b.Fatal(err)
		}
		if (e.Kind == PasteEnd || e.Kind == Key) && result != EditEdited {
			b.Fatal(result)
		}
	}
	b.SetBytes(size)
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		parser.Feed(paste, send)
		send(Event{Kind: Key, Rune: 'z', Mods: Ctrl}) // Undo the complete paste.
	}
}

func TestFocusPathRestore(t *testing.T) {
	r, s := newRouter(t, 2), surface(t)
	root := []FocusRegion{{ID: 10, Area: Rect{0, 0, 6, 1}}, {ID: 11, Area: Rect{0, 1, 6, 1}}}
	review := append([]FocusRegion(nil), root...)
	review[0].Modal, review[1].Modal = true, true
	draw := func(want FocusID, regions []FocusRegion, path ...uint32) {
		t.Helper()
		if id, err := r.SyncPath(s, regions, path); err != nil || id != want {
			t.Fatalf("path %v got %d, %v, want %d", path, id, err, want)
		}
	}
	draw(10, root)
	check(t, r.Set(11))
	if id, err := r.Sync(s, review, true); err != nil || id != 10 {
		t.Fatal(id, err)
	}
	check(t, r.Set(11))
	check(t, r.Invalidate())
	enter := Event{Kind: Key, Code: Enter}
	if got := route(t, r, enter); got.Target != 0 || !got.Consumed {
		t.Fatal(got)
	}
	draw(10, review[:1], 1, 7)
	draw(0, nil, 1, 7)
	if got := route(t, r, enter); got.Target != 0 || !got.Consumed {
		t.Fatal(got)
	}
	review[1].Area = Rect{}
	draw(0, review, 1)
	if got := route(t, r, enter); got.Target != 0 || !got.Consumed {
		t.Fatal(got)
	}
	review[1].Area = root[1].Area
	if id, err := r.Sync(s, review, true); err != nil || id != 11 {
		t.Fatal(id, err)
	}
	draw(10, review[:1], 1, 7)
	review[1].Disabled = true
	draw(10, review, 1)
	if id, err := r.Sync(s, root, false); err != nil || id != 11 {
		t.Fatal(id, err)
	}
}

func TestFocusPathReplacement(t *testing.T) {
	r, s := newRouter(t, 2), surface(t)
	alias := *r
	controls := []FocusRegion{{ID: 10, Area: Rect{0, 0, 6, 1}, Modal: true}, {ID: 11, Area: Rect{0, 1, 6, 1}, Modal: true, Capture: true}}
	path := []uint32{7, 9}
	draw := func(want FocusID) {
		t.Helper()
		if id, err := alias.SyncPath(s, controls, path); err != nil || id != want {
			t.Fatal(id, err)
		}
	}
	draw(10)
	pointer := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 1, Y: 1}
	route(t, r, pointer)
	draw(11)
	if held, err := r.Pressed(); err != nil || held != 11 {
		t.Fatal(held, err)
	}
	path[1] = 12
	draw(10)
	if held, err := r.Pressed(); err != nil || held != 0 {
		t.Fatal(held, err)
	}
	if id, err := r.Captured(); err != nil || id != 0 {
		t.Fatal(id, err)
	}
	pointer.Action = Release
	if got := route(t, r, pointer); got.Target != 0 {
		t.Fatal(got)
	}
	if id, err := r.Confirmed(); err != nil || id != 0 {
		t.Fatal(id, err)
	}
	if got := route(t, r, Event{Kind: PasteBegin}); got.Target != 10 {
		t.Fatal(got)
	}
	path[0] = 8
	draw(10)
	for _, e := range []Event{{Kind: PasteByte, Byte: 'x'}, {Kind: PasteEnd}} {
		if got := route(t, r, e); got.Target != 0 || !got.Consumed {
			t.Fatal(got)
		}
	}
}

func TestFocusPathInvalidClearsHistory(t *testing.T) {
	r, s := newRouter(t, 2), surface(t)
	root := []FocusRegion{{ID: 10, Area: Rect{0, 0, 6, 1}}, {ID: 11, Area: Rect{0, 1, 6, 1}}}
	modal := []FocusRegion{{ID: 10, Area: s.Area(), Modal: true}}
	path := make([]uint32, MaxFocusDepth+1)
	for i := range path {
		path[i] = uint32(i + 1)
	}
	for _, bad := range [][]uint32{{0}, {7, 7}, path} {
		if id, err := r.SyncPath(s, root, nil); err != nil || id != 10 {
			t.Fatal(id, err)
		}
		check(t, r.Set(11))
		if id, err := r.SyncPath(s, modal, path[:MaxFocusDepth]); err != nil || id != 10 {
			t.Fatal(id, err)
		}
		if id, err := r.SyncPath(s, modal, bad); err != ErrRange || id != 0 {
			t.Fatal(id, err)
		}
		if _, err := r.Handle(Event{Kind: Key, Code: Enter}); err != ErrRange {
			t.Fatal(err)
		}
		if id, err := r.Hit(0, 0); err != nil || id != 0 {
			t.Fatal(id, err)
		}
		if id, err := r.Sync(s, root, false); err != nil || id != 10 {
			t.Fatal(id, err)
		}
	}
	check(t, r.Close())
	if _, err := r.SyncPath(s, root, nil); err != ErrFocusClosed {
		t.Fatal(err)
	}
}
