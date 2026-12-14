//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"strings"
	"testing"
)

func TestFormRowMeasure(t *testing.T) {
	row := FormRow{Label: "名前", Message: "検証中", Status: FormPending, MinInput: 8}
	for _, tc := range []struct {
		w, h int
		want FormLayout
	}{
		{14, 0, FormLayout{Height: 3, LabelClipped: true, MessageClipped: true}},
		{14, 1, FormLayout{Height: 3, Label: Rect{0, 0, 3, 1}, Input: Rect{6, 0, 8, 1}, Marker: Rect{4, 0, 1, 1}, LabelClipped: true, MessageClipped: true}},
		{14, 2, FormLayout{Height: 3, Stacked: true, Label: Rect{2, 0, 4, 1}, Input: Rect{0, 1, 14, 1}, Message: Rect{8, 0, 6, 1}, Marker: Rect{0, 0, 1, 1}}},
		{15, 2, FormLayout{Height: 2, Label: Rect{0, 0, 4, 1}, Input: Rect{7, 0, 8, 1}, Message: Rect{7, 1, 8, 1}, Marker: Rect{5, 0, 1, 1}}},
		{2, 1, FormLayout{Height: 3, Input: Rect{0, 0, 2, 1}, LabelClipped: true, MessageClipped: true}},
		{0, 2, FormLayout{LabelClipped: true, MessageClipped: true}},
	} {
		got, err := MeasureFormRow(tc.w, tc.h, row)
		check(t, err)
		if got != tc.want {
			t.Errorf("%dx%d: got %+v, want %+v", tc.w, tc.h, got, tc.want)
		}
	}
}

func TestFormRowNested(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(18, 4))
	check(t, s.Fill(0, 0, 18, 4, '#', Style{}))
	check(t, s.SetTextCursor(3, 2))
	parent, err := s.View(Rect{1, 1, 15, 2})
	check(t, err)
	row := FormRow{Label: "名前", Message: "検証中", Status: FormPending, MinInput: 8}
	loc := Rect{1, 0, 80, 4}
	layout, err := parent.FormRow(loc, row)
	check(t, err)
	measured, err := MeasureFormRow(14, 2, row)
	check(t, err)
	if layout != measured {
		t.Fatal(layout, measured)
	}
	snap, err := s.Snapshot()
	check(t, err)
	if snap != "##################\n##~ 名前  検証中##\n##################\n##################" {
		t.Fatalf("%q", snap)
	}
	if x, y, ok, err := s.TextCursor(); err != nil || !ok || x != 3 || y != 2 {
		t.Fatal(x, y, ok, err)
	}

	// The field and focus router share one absolute input rectangle.
	panel, err := parent.View(loc)
	check(t, err)
	input, err := panel.View(layout.Input)
	check(t, err)
	area := input.Bounds()
	if area != (Rect{2, 2, 14, 1}) {
		t.Fatal(area)
	}
	focus := newRouter(t, 1)
	id, err := focus.Sync(s, []FocusRegion{{ID: 1, Area: area, Capture: true}}, false)
	check(t, err)
	f := testField(t, "ab", 32)
	check(t, f.Draw(s, area, "", id == 1, DefaultTheme()))
	click := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 3, Y: 2}
	if got := route(t, focus, click); got.Target != 1 || got.X != 1 || got.Y != 0 {
		t.Fatal(got)
	}
	fieldEvent(t, f, click, FieldMoved)
	if state, err := f.State(); err != nil || state.Cursor != 1 {
		t.Fatal(state, err)
	}
}

func TestFormRowStatusAndAlignment(t *testing.T) {
	s := surface(t)
	theme := HighContrastLight()
	area := Rect{19, 6, 80, 4} // Clips to 21 by 2.
	row := FormRow{Label: "Host", LabelWidth: 6, ReserveMessage: true}
	for i, glyph := range []string{" ", "~", "+", "!"} {
		row.Status = FormStatus(i)
		if i > 0 {
			row.Message = "Check"
		}
		p, err := s.FormRow(area, row, theme)
		check(t, err)
		if p.Height != 2 || p.Stacked || p.Input != (Rect{9, 0, 12, 1}) || p.Message != (Rect{9, 1, 12, 1}) {
			t.Fatal(p)
		}
		marker, ok, err := s.CellAt(area.X+7, area.Y)
		check(t, err)
		if !ok || marker.Text() != glyph || marker.Style.BG != theme.BG {
			t.Fatal(marker)
		}
		if i > 0 && (marker.Style.FG != theme.Accent || marker.Style.Attrs&Bold == 0) {
			t.Fatal(marker)
		}
		if i == int(FormInvalid) && marker.Style.Attrs&Reverse == 0 {
			t.Fatal(marker)
		}
	}
	// The default minimum input is 12. One fewer cell forces stacking.
	p, err := MeasureFormRow(20, 3, row)
	check(t, err)
	if !p.Stacked || p.Input != (Rect{0, 1, 20, 1}) {
		t.Fatal(p)
	}
}

func TestFormRowLiteralText(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(8, 2))
	check(t, s.Fill(0, 0, 8, 2, '.', Style{}))
	_, err := s.FormRow(s.Area(), FormRow{Label: "A\nB", Message: "M\x1b", MinInput: 2})
	check(t, err)
	snap, err := s.Snapshot()
	check(t, err)
	if snap != "A�B   ..\n      M�" {
		t.Fatalf("%q", snap)
	}
}

func TestFormRowValidation(t *testing.T) {
	s := surface(t)
	v, err := s.View(s.Area())
	check(t, err)
	for _, size := range [][2]int{{-1, 1}, {0, -1}, {MaxAxis + 1, 0}, {1, MaxAxis + 1}} {
		if _, err := MeasureFormRow(size[0], size[1], FormRow{}); err != ErrRange {
			t.Fatal(size, err)
		}
	}
	long := strings.Repeat("a", MaxText-1)
	if _, err := MeasureFormRow(MaxAxis, MaxAxis, FormRow{Label: long, Message: "x"}); err != nil {
		t.Fatal(err)
	}
	frame(t, s)
	for i, bad := range []FormRow{
		{Label: "\xff"}, {Message: "\xff"}, {Status: 4}, {MinInput: -1}, {LabelWidth: -1}, {Label: long, Message: "xx"},
	} {
		if _, err := MeasureFormRow(4, 1, bad); err != ErrRange {
			t.Fatal(i, err)
		}
		if got, err := s.FormRow(s.Area(), bad); err != ErrRange || got != (FormLayout{}) {
			t.Fatal(i, got, err)
		}
	}
	for _, themes := range [][]Theme{{{Accent: 1 << 24}}, {{}, {}}} {
		if _, err := v.FormRow(v.Area(), FormRow{}, themes...); err != ErrRange {
			t.Fatal(err)
		}
	}
	if _, err := v.FormRow(Rect{X: -1}, FormRow{}); err != ErrRange {
		t.Fatal(err)
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid row changed grid")
	}
	check(t, s.Resize(16, 4))
	if _, err := v.FormRow(Rect{}, FormRow{}); err != ErrClosed {
		t.Fatal(err)
	}
	check(t, s.Close())
	if _, err := s.FormRow(Rect{}, FormRow{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func BenchmarkFormRow(b *testing.B) {
	s, err := New(24, 3)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	row := FormRow{Label: "名前", Message: "検証中", Status: FormPending, MinInput: 8}
	area, theme := s.Area(), DuskTheme()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if _, err := s.FormRow(area, row, theme); err != nil {
			b.Fatal(err)
		}
	}
}
