//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"reflect"
	"strings"
	"testing"
)

func testHints() []Hint {
	save, bare := "存", ""
	return []Hint{
		{Key: "F1", Label: "Help"},
		{Key: "Enter", Label: "保存", Compact: &save, Priority: 255},
		{Key: "Esc", Label: "Quit", Compact: &bare, Priority: 9},
	}
}

func TestMeasureHints(t *testing.T) {
	items := testHints()
	for _, tc := range []struct {
		width int
		want  HintSpans
	}{
		{0, HintSpans{{}, {}, {}}},
		{2, HintSpans{{}, {}, {}}},
		{7, HintSpans{{}, {}, {0, 3, true}}},
		{10, HintSpans{{}, {0, 10, false}, {}}},
		{12, HintSpans{{}, {0, 8, true}, {9, 3, true}}},
		{14, HintSpans{{}, {0, 10, false}, {11, 3, true}}},
		{20, HintSpans{{0, 7, false}, {8, 8, true}, {17, 3, true}}},
		{29, HintSpans{{0, 7, false}, {9, 10, false}, {21, 8, false}}},
	} {
		got, err := MeasureHints(tc.width, items, HintStyle{})
		check(t, err)
		if !reflect.DeepEqual(got, tc.want) {
			t.Errorf("width %d: got %v, want %v", tc.width, got, tc.want)
		}
	}
	// A blank key never competes for space. Earlier entries win ties.
	got, err := MeasureHints(4, []Hint{{Key: "　", Priority: 3}, {Key: "e\u0301"}, {Key: "海"}}, HintStyle{Alignment: AlignRight, Gap: 1})
	check(t, err)
	if !reflect.DeepEqual(got, HintSpans{{}, {0, 1, false}, {2, 2, false}}) {
		t.Fatal(got)
	}
	got, err = MeasureHints(3, []Hint{{Key: "海"}, {Key: "A"}}, HintStyle{Alignment: AlignRight})
	check(t, err)
	if !reflect.DeepEqual(got, HintSpans{{1, 2, false}, {}}) {
		t.Fatal(got)
	}
	for _, column := range []int{-1, 0, 3, math.MaxInt} {
		if _, ok := got.Hit(column); ok {
			t.Fatal(column)
		}
	}
	for _, column := range []int{1, 2} {
		if i, ok := got.Hit(column); !ok || i != 0 {
			t.Fatal(column, i, ok)
		}
	}
}

func TestHintRowClippingAndFeedback(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(16, 2))
	check(t, s.Fill(0, 0, 16, 2, '#', Style{}))
	v, err := s.View(Rect{1, 0, 13, 2})
	check(t, err)
	area := Rect{1, 0, 16, 2}
	items := testHints()
	style := DuskTheme().HintStyle()
	measured, err := MeasureHints(12, items, style)
	check(t, err)
	for _, pressed := range []*int{nil, new(int)} {
		if pressed != nil {
			*pressed = 1
		}
		style.Pressed = pressed
		got, err := v.Hints(area, items, style)
		check(t, err)
		if !reflect.DeepEqual(got, measured) {
			t.Fatal(got, measured)
		}
		for col, index := range []int{1, 1, 1, 1, 1, 1, 1, 1, -1, 2, 2, 2} {
			i, ok := got.Hit(col)
			if ok != (index >= 0) || ok && i != index {
				t.Fatal(col, i, ok)
			}
		}
		snap, err := s.Snapshot()
		check(t, err)
		if snap != "##Enter 存 Esc##\n################" {
			t.Fatalf("row = %q", snap)
		}
		for _, x := range []int{0, 5, 6, 7, 8, 9} {
			c, ok, err := s.CellAt(2+x, 0)
			check(t, err)
			want := *style.Label
			if x == 0 || x == 9 {
				want = *style.Key
			}
			if pressed != nil && x < 8 {
				want.Attrs |= Reverse | Underline
			}
			if !ok || c.Style != want {
				t.Fatal(x, c, want)
			}
		}
	}
	// Empty input clears only the clipped row, while an empty area paints nothing.
	spans, err := s.Hints(Rect{2, 0, 12, 2}, nil, HintStyle{})
	check(t, err)
	if len(spans) != 0 {
		t.Fatal(spans)
	}
	spans, err = v.Hints(Rect{0, 2, 13, 2}, items, HintStyle{})
	check(t, err)
	if !reflect.DeepEqual(spans, HintSpans{{}, {}, {}}) {
		t.Fatal(spans)
	}
	snap, err := s.Snapshot()
	check(t, err)
	if snap != "##            ##\n################" {
		t.Fatal(snap)
	}
	check(t, s.Resize(8, 2))
	if _, err := v.Hints(area, items, HintStyle{}); err != ErrClosed {
		t.Fatal(err)
	}
	check(t, s.Close())
	if _, err := s.Hints(area, items, HintStyle{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestHintLimits(t *testing.T) {
	s := surface(t)
	area := s.Area()
	items := make([]Hint, MaxHints)
	for i := range items {
		items[i].Key = "A"
	}
	got, err := MeasureHints(MaxAxis, items, HintStyle{})
	check(t, err)
	if len(got) != MaxHints || got[MaxHints-1].Width != 1 {
		t.Fatal(got)
	}
	bare := ""
	for _, size := range []int{255, 256, 257, MaxText} {
		large := []Hint{{Key: "A", Label: strings.Repeat("a", size-1), Compact: &bare}}
		spans, err := s.Hints(area, large, HintStyle{})
		check(t, err)
		if !reflect.DeepEqual(spans, HintSpans{{0, 1, true}}) {
			t.Fatal(size, spans)
		}
	}
	invalid := "\xff"
	frame(t, s)
	for _, bad := range [][]Hint{
		make([]Hint, MaxHints+1), {{Key: "F", Label: strings.Repeat("b", MaxText)}},
		{{Key: "F", Priority: -1}}, {{Key: "F", Priority: 256}},
		{{Key: invalid}}, {{Key: "F", Label: invalid}}, {{Key: "F", Compact: &invalid}},
	} {
		if spans, err := s.Hints(area, bad, HintStyle{}); err != ErrRange || spans != nil {
			t.Fatal(len(bad), err)
		}
	}
	negative, past := -1, 1
	for _, style := range []HintStyle{
		{Gap: -1}, {Alignment: AlignRight + 1}, {Pressed: &negative}, {Pressed: &past},
		{Key: &Style{FG: 1 << 24}}, {Label: &Style{Attrs: 64}},
	} {
		if _, err := s.Hints(area, items[:1], style); err != ErrRange {
			t.Fatal(style, err)
		}
	}
	for _, w := range []int{-1, MaxAxis + 1} {
		if _, err := MeasureHints(w, items, HintStyle{}); err != ErrRange {
			t.Fatal(w, err)
		}
	}
	if _, err := s.Hints(Rect{X: -1}, items, HintStyle{}); err != ErrRange {
		t.Fatal(err)
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("bad hint changed grid")
	}
}

func BenchmarkHints(b *testing.B) {
	s, err := New(40, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	items := testHints()
	area := s.Area()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := s.Hints(area, items, HintStyle{}); err != nil {
			b.Fatal(err)
		}
	}
}
