//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"strings"
	"sync"
	"testing"
)

func TestDiffViewNavigation(t *testing.T) {
	v, err := NewDiffView("--- a/file\n+++ b/file\n@@ -1 +1 @@\n-old\n+新しい" + strings.Repeat("界", 60) + "\n@@ -6 +6 @@\n-old2\n+new2\n")
	check(t, err)
	defer v.Close()
	s := surface(t)
	draw := func(width int) {
		t.Helper()
		check(t, s.Resize(width, 9))
		check(t, v.Draw(s, s.Area(), DefaultTheme()))
	}
	info := func() DiffInfo {
		t.Helper()
		i, err := v.Info()
		check(t, err)
		return i
	}
	move := func(code KeyCode, r rune) {
		t.Helper()
		changed, err := v.Handle(Event{Kind: Key, Code: code, Rune: r})
		check(t, err)
		if !changed {
			t.Fatalf("no change with key %v %q", code, r)
		}
	}
	check(t, v.SetSplit(true))
	draw(71)
	want := DiffInfo{Files: 1, Hunks: 2, Additions: 2, Deletions: 2, Rows: 6, HasSelection: true, HasHunk: true}
	if got := info(); got != want {
		t.Fatalf("initial info %+v", got)
	}
	move(Down, 0)
	move(Down, 0)
	draw(72)
	want.Selected, want.Split = 2, true
	if got := info(); got != want {
		t.Fatalf("split info %+v", got)
	}
	snap, err := s.Snapshot()
	check(t, err)
	if !strings.Contains(snap, "新しい") || !strings.Contains(snap, "old") {
		t.Fatal(snap)
	}
	move(Right, 0)
	if info().Offset == 0 {
		t.Fatal("no horizontal pan")
	}
	move(Char, '0')
	draw(71)
	want.Split = false
	if got := info(); got != want {
		t.Fatalf("unified info %+v", got)
	}
	move(Char, 'n')
	want.Selected, want.Hunk = 3, 1
	if got := info(); got != want {
		t.Fatalf("next hunk %+v", got)
	}
	move(Char, 'p')
	check(t, v.SetSplit(false))
	draw(90)
	want.Selected, want.Hunk = 0, 0
	if got := info(); got != want {
		t.Fatalf("previous hunk %+v", got)
	}
	if changed, err := v.Handle(Event{Kind: Key, Code: Escape}); err != nil || changed {
		t.Fatal(changed, err)
	}
}

func TestDiffViewSearch(t *testing.T) {
	v, err := NewDiffView("@@ -1 +1 @@\n-café\n+CAFÉ\n@@ -9 +9 @@\n thé\n")
	check(t, err)
	defer v.Close()
	check(t, v.SetSplit(true))
	s := surface(t)
	check(t, s.Resize(80, 6))
	check(t, v.Draw(s, s.Area(), DefaultTheme()))
	if ok, err := v.SelectRow(1); err != nil || !ok {
		t.Fatal(ok, err)
	}
	for _, step := range []struct {
		backwards bool
		row       int
	}{{false, 2}, {false, 4}, {false, 1}, {true, 4}, {true, 2}} {
		ok, err := v.Find("É", step.backwards)
		check(t, err)
		info, err := v.Info()
		check(t, err)
		if !ok || !info.Split || !info.HasSelection || info.Selected != step.row {
			t.Fatalf("want row %d, found %v, got %+v", step.row, ok, info)
		}
	}
	for _, row := range []int{-1, 5, int(^uint(0) >> 1)} {
		if ok, err := v.SelectRow(row); err != nil || ok {
			t.Fatal(row, ok, err)
		}
	}
	if ok, err := v.Find("\xff", false); ok || err != ErrRange {
		t.Fatal(ok, err)
	}
	check(t, v.ClearMatch())
	for _, query := range []string{"", "@@"} {
		if ok, err := v.Find(query, false); err != nil || ok {
			t.Fatal(query, ok, err)
		}
	}
	if info, err := v.Info(); err != nil || !info.HasSelection || info.Selected != 2 {
		t.Fatal(info, err)
	}
}

func TestDiffViewInput(t *testing.T) {
	for i, patch := range []string{
		"@@ -1 +1 @@\n-old\n", "@@ -0,0 +1 @@\n+\xff\n",
		strings.Repeat("a", 8<<20+1),
		strings.Repeat("@@ -1 +1 @@\n-a\n+b\n", 10001),
		"@@ -0,0 +1,100000 @@\n" + strings.Repeat("+a\n", 100000),
	} {
		if v, err := NewDiffView(patch); err != ErrRange {
			v.Close()
			t.Errorf("invalid patch %d: %v", i, err)
		}
	}
	v, err := NewDiffView("@@ -0,0 +1 @@\n+\x00\n")
	check(t, err)
	check(t, v.Close())
	v, err = NewDiffView("")
	check(t, err)
	defer v.Close()
	s := surface(t)
	check(t, v.Draw(s, s.Area(), DefaultTheme()))
	if i, err := v.Info(); i != (DiffInfo{}) || err != nil {
		t.Fatal(i, err)
	}
	if text, err := s.Snapshot(); err != nil || !strings.Contains(text, "No changes") {
		t.Fatal(text, err)
	}
}

func TestPaletteAndDiffLifetime(t *testing.T) {
	p, err := NewCommandPalette([]PaletteCommand{{Title: "Open"}})
	check(t, err)
	v, err := NewDiffView("")
	check(t, err)
	defer p.Close()
	defer v.Close()
	s := surface(t)
	area := s.Area()
	for _, draw := range []func(*Surface, Rect, Theme) error{p.Draw, v.Draw} {
		if err := draw(s, Rect{X: -1}, DefaultTheme()); err != ErrRange {
			t.Fatal(err)
		}
		if err := draw(nil, area, DefaultTheme()); err != ErrClosed {
			t.Fatal(err)
		}
	}
	bad := Event{Kind: Key, Code: F12 + 1}
	if _, err := p.Handle(bad); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := v.Handle(bad); err != ErrRange {
		t.Fatal(err)
	}
	pa, va := *p, *v
	var wg sync.WaitGroup
	wg.Add(1)
	go func() {
		defer wg.Done()
		for i := 0; i < 20; i++ {
			if err := pa.Draw(s, area, DefaultTheme()); err != nil && err != ErrPaletteClosed {
				t.Error(err)
			}
			if err := va.Draw(s, area, DefaultTheme()); err != nil && err != ErrDiffClosed {
				t.Error(err)
			}
		}
	}()
	check(t, p.Close())
	check(t, v.Close())
	wg.Wait()
	check(t, pa.Close())
	check(t, va.Close())
	if _, err := pa.Count(); err != ErrPaletteClosed {
		t.Fatal(err)
	}
	if _, err := va.Info(); err != ErrDiffClosed {
		t.Fatal(err)
	}
	for _, closed := range []*DiffView{nil, {}, &va} {
		if _, err := closed.SelectAt(0, 0); err != ErrDiffClosed {
			t.Fatal(err)
		}
		if err := closed.DrawDusk(s, area); err != ErrDiffClosed {
			t.Fatal(err)
		}
		if _, err := closed.SelectRow(0); err != ErrDiffClosed {
			t.Fatal(err)
		}
		if _, err := closed.Find("x", false); err != ErrDiffClosed {
			t.Fatal(err)
		}
		if err := closed.ClearMatch(); err != ErrDiffClosed {
			t.Fatal(err)
		}
	}
}

func TestDiffViewDuskAndPointer(t *testing.T) {
	v, err := NewDiffView("--- a/n.go\n+++ b/n.go\n@@ -1 +1 @@\n-var n = 1\n+var n = 2\n")
	check(t, err)
	defer v.Close()
	s := surface(t)
	check(t, s.Resize(90, 8))
	area := Rect{X: 3, Y: 1, Width: 80, Height: 6}
	click := func(x, y int, hit bool, row int) {
		t.Helper()
		ok, err := v.SelectAt(x, y)
		check(t, err)
		info, err := v.Info()
		check(t, err)
		if ok != hit || !info.HasSelection || info.Selected != row {
			t.Fatalf("SelectAt(%d, %d) = %v, info %+v", x, y, ok, info)
		}
	}
	click(70, 3, false, 0)
	check(t, v.DrawDusk(s, area))
	frame, err := s.Render()
	check(t, err)
	if !strings.Contains(string(frame), "38;2;199;171;255") {
		t.Fatal("missing Dusk keyword color")
	}
	click(7, 4, true, 2)
	check(t, v.SetSplit(true))
	check(t, v.DrawDusk(s, area))
	click(7, 3, true, 1)
	click(70, 3, true, 2)
	click(-1, 3, false, 2)
	click(83, 3, false, 2)
	click(7, 4, false, 2)
	check(t, v.Draw(s, area, DefaultTheme()))
	click(7, 3, true, 1)
}
