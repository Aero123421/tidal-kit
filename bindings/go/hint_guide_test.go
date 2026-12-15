//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"strings"
	"testing"
)

func TestHintGuidePages(t *testing.T) {
	s := surface(t)
	items := []Hint{{Key: "A", Label: "Add"}, {Key: "B", Label: "Back"}, {Key: "C", Label: "Copy"}, {Key: "Q", Label: "Quit", Priority: 9}}
	area := Rect{Width: 20, Height: 2}
	opts := HintGuideOptions{}
	top, err := MeasureHintGuide(20, 2, items, opts)
	check(t, err)
	if top.Next.Item != 1 || top.PageDown.Item != 2 || top.PageDown != top.Last || top.Previous != top.First || top.Rows != 2 || top.TotalRows != 4 || top.End != 2 || top.Count != 4 {
		t.Fatal(top)
	}
	opts.First = GuidePosition{Item: 99, Line: 99}
	end, err := s.HintGuide(area, items, opts)
	check(t, err)
	if end.First != top.Last || end.Previous != top.Next || end.PageUp != top.First || end.Next != end.First || end.PageDown != end.First || end.End != 4 {
		t.Fatal(end)
	}
	items = []Hint{{Key: "?", Label: "abcdefghijklmno"}}
	area.Width = 4
	opts.First = GuidePosition{}
	short, err := MeasureHintGuide(4, 2, items, opts)
	check(t, err)
	if short.LabelX != 0 || short.Next.Line != 1 || short.PageDown.Line != 2 || short.Last.Line != 3 {
		t.Fatal(short)
	}
	opts.First = short.PageDown
	page, err := s.HintGuide(area, items, opts)
	check(t, err)
	text, err := s.Snapshot()
	check(t, err)
	if page.First != opts.First || page.Previous != short.Next || !strings.HasPrefix(text, "efgh") {
		t.Fatal(page, text)
	}
	zero, err := MeasureHintGuide(4, 0, items, opts)
	check(t, err)
	if zero.End != 0 || zero.TotalRows != short.TotalRows || zero.First != (GuidePosition{}) {
		t.Fatal(zero)
	}
}

func TestHintGuideCanvas(t *testing.T) {
	s := surface(t)
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	c, err := s.View(Rect{1, 1, 12, 4})
	check(t, err)
	bare := ""
	items := []Hint{{Key: "界", Label: "保存", Compact: &bare}, {Key: "e\u0301", Label: "戻る"}}
	key, body := Color(0x123456), Color(0xabcdef)
	opts := HintGuideOptions{Gap: 1, MinLabel: 8, System: DesignSystem{Styles: map[DesignPart]StylePatch{
		PartTitle: {FG: &key, Opacity: 255, Add: Underline}, PartBody: {FG: &body, Opacity: 255},
	}}}
	want, err := MeasureHintGuide(11, 3, items, opts)
	check(t, err)
	got, err := c.HintGuide(Rect{1, 1, 35, 7}, items, opts)
	check(t, err)
	if got != want || got.LabelX != 3 || got.Rows != 2 {
		t.Fatal(got, want)
	}
	for _, p := range []struct {
		x, y int
		text string
	}{
		{1, 2, "#"}, {2, 2, "界"}, {5, 2, "保"}, {7, 2, "存"}, {2, 3, "e\u0301"}, {12, 4, " "}, {13, 4, "#"}, {12, 5, "#"},
	} {
		cell, ok, err := s.CellAt(p.x, p.y)
		check(t, err)
		if !ok || cell.Text() != p.text {
			t.Fatal(p, cell)
		}
		if p.text == "界" && (cell.Style.FG != key || cell.Style.Attrs&Underline == 0) || p.text == "保" && cell.Style.FG != body {
			t.Fatal(p, cell.Style)
		}
	}
	check(t, s.Resize(32, 5))
	if _, err := c.HintGuide(c.Area(), items, opts); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestHintGuideDisabled(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(20, 64))
	items := make([]Hint, 64)
	for i := range items {
		items[i] = Hint{Key: "X", Label: "Command"}
	}
	opts := HintGuideOptions{Disabled: []int{0, 31, 32, 63}}
	page, err := s.HintGuide(s.Area(), items, opts)
	check(t, err)
	if page.Rows != 64 || page.LabelX != 3 {
		t.Fatal(page)
	}
	for i := range items {
		for x, part := range map[int]DesignPart{0: PartTitle, page.LabelX: PartBody} {
			var state DesignState
			if part == PartTitle && (i == 0 || i == 31 || i == 32 || i == 63) {
				state = StateDisabled
			}
			want, err := opts.System.Style(part, state)
			check(t, err)
			cell, ok, err := s.CellAt(x, i)
			check(t, err)
			if !ok || cell.Style != want {
				t.Fatal(i, part, cell, want)
			}
		}
	}
}

func TestHintGuideValidation(t *testing.T) {
	s := surface(t)
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	before, err := s.Snapshot()
	check(t, err)
	items := []Hint{{Key: "A", Label: "Add"}}
	for _, opts := range []HintGuideOptions{
		{First: GuidePosition{Item: -1}}, {First: GuidePosition{Line: -1}},
		{Gap: -1}, {Gap: MaxAxis + 1}, {MinLabel: -1}, {MinLabel: MaxAxis + 1},
		{Disabled: []int{-1}}, {Disabled: []int{1}},
		{System: DesignSystem{Styles: map[DesignPart]StylePatch{PartTitle: {Opacity: 256}}}},
		{System: DesignSystem{Density: 99}},
	} {
		if _, err := s.HintGuide(s.Area(), items, opts); err != ErrRange {
			t.Fatal(opts, err)
		}
	}
	bad, huge := "\xff", strings.Repeat("x", MaxText)
	for _, values := range [][]Hint{
		make([]Hint, MaxHints+1), {{Priority: -1}}, {{Priority: 256}}, {{Key: bad}}, {{Label: bad}}, {{Compact: &bad}}, {{Key: "A", Compact: &huge}},
	} {
		if _, err := s.HintGuide(s.Area(), values, HintGuideOptions{}); err != ErrRange {
			t.Fatal(err)
		}
	}
	for _, size := range [][2]int{{-1, 1}, {1, -1}, {MaxAxis + 1, 1}, {1, MaxAxis + 1}} {
		if _, err := MeasureHintGuide(size[0], size[1], items, HintGuideOptions{}); err != ErrRange {
			t.Fatal(size, err)
		}
	}
	after, err := s.Snapshot()
	check(t, err)
	if before != after {
		t.Fatal("invalid guide changed surface")
	}
}
