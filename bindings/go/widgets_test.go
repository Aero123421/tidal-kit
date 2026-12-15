//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"reflect"
	"strings"
	"sync"
	"testing"
)

func newTestPicker(t *testing.T, labels []string) *Picker {
	t.Helper()
	p, err := NewPicker(labels)
	check(t, err)
	t.Cleanup(func() { _ = p.Close() })
	return p
}

func sendEvent(t *testing.T, p *Picker, e Event) PickResult {
	t.Helper()
	r, err := p.Handle(e)
	check(t, err)
	return r
}

func TestArrangeResponsiveColumns(t *testing.T) {
	tracks := []TrackSpec{{Min: 12, Max: 16, Priority: 1}, {Min: 24}, {Min: 10, Max: 10, Priority: 2}}
	for _, tc := range []struct {
		width int
		want  Arrangement
	}{
		{66, Arrangement{Rects: []Rect{{3, 5, 16, 8}, {21, 5, 36, 8}, {59, 5, 10, 8}}, Fits: true, Shown: 3, Gap: 2}},
		{35, Arrangement{Rects: []Rect{{}, {3, 5, 24, 8}, {28, 5, 10, 8}}, Fits: true, Shown: 2, Gap: 1}},
		{33, Arrangement{Rects: []Rect{{}, {3, 5, 33, 8}, {}}, Fits: true, Shown: 1}},
		{23, Arrangement{Rects: []Rect{{}, {}, {}}, Spare: 23}},
	} {
		got, err := Arrange(Rect{3, 5, tc.width, 8}, SplitColumns, 2, tracks...)
		check(t, err)
		if !reflect.DeepEqual(got, tc.want) {
			t.Fatalf("width %d: got %+v, want %+v", tc.width, got, tc.want)
		}
	}
}

func TestArrangeRows(t *testing.T) {
	bounds := Rect{2, 3, 5, 9}
	rows, err := Arrange(bounds, SplitRows, 1, TrackSpec{}, TrackSpec{Weight: 2})
	check(t, err)
	if !reflect.DeepEqual(rows.Rects, []Rect{{2, 3, 5, 3}, {2, 7, 5, 5}}) {
		t.Fatal(rows)
	}
	// Skip a large optional track, then take the earlier equal-priority one.
	plan, err := Arrange(bounds, SplitRows, 1,
		TrackSpec{Min: 10, Priority: 3}, TrackSpec{Min: 6, Max: 6, Priority: 1}, TrackSpec{Min: 6, Priority: 1})
	check(t, err)
	if plan.Shown != 1 || plan.Rects[1].Height != 6 || plan.Gap != 0 || plan.Spare != 3 {
		t.Fatal(plan)
	}
	max, err := Arrange(Rect{Width: 64, Height: 1}, SplitColumns, 1, make([]TrackSpec, 64)...)
	check(t, err)
	if max.Shown != 64 || max.Rects[63].X != 63 {
		t.Fatal(max)
	}
}

func TestArrangeRejectsInvalidInputs(t *testing.T) {
	bounds := Rect{Width: 20, Height: 6}
	for _, spec := range []TrackSpec{
		{Min: -1}, {Max: -1}, {Priority: -1}, {Weight: -1}, {Min: 4, Max: 3},
		{Min: MaxAxis + 1}, {Max: MaxAxis + 1}, {Priority: 256}, {Weight: 65536},
	} {
		if _, err := Arrange(bounds, SplitColumns, 0, spec); err != ErrRange {
			t.Fatal(spec, err)
		}
	}
	for _, tc := range []struct {
		area       Rect
		axis       SplitAxis
		gap, count int
	}{
		{bounds, SplitRows, 1, 0}, {bounds, SplitRows, 1, 65}, {bounds, SplitAxis(2), 1, 1},
		{bounds, SplitRows, -1, 1}, {bounds, SplitRows, MaxAxis + 1, 1},
		{Rect{-1, 0, 1, 1}, SplitRows, 0, 1}, {Rect{0, MaxAxis, 1, 1}, SplitRows, 0, 1},
	} {
		if _, err := Arrange(tc.area, tc.axis, tc.gap, make([]TrackSpec, tc.count)...); err != ErrRange {
			t.Fatal(tc, err)
		}
	}
}

func TestFlowWrapAndClip(t *testing.T) {
	buttons := []FlowItem{{6, 1}, {5, 1}, {6, 1}, {10, 1}}
	mixed := []FlowItem{{0, 1}, {3, 2}, {2, 0}, {4, 1}, {15, 3}, {1, 1}}
	empty := FlowResult{Rects: []Rect{{}, {}}}
	for _, tc := range []struct {
		bounds Rect
		align  Alignment
		items  []FlowItem
		want   FlowResult
	}{
		{Rect{2, 3, 0, 5}, AlignLeft, buttons[:2], empty},
		{Rect{2, 3, 30, 0}, AlignLeft, buttons[:2], empty},
		{Rect{2, 3, 30, 5}, AlignLeft, []FlowItem{{0, 1}, {1, 0}}, empty},
		{Rect{2, 3, 30, 5}, AlignCenter, buttons, FlowResult{
			Rects:  []Rect{{2, 3, 6, 1}, {9, 3, 5, 1}, {15, 3, 6, 1}, {22, 3, 10, 1}},
			Height: 1, Lines: 1, Shown: 4}},
		{Rect{2, 3, 17, 3}, AlignCenter, buttons, FlowResult{
			Rects:  []Rect{{4, 3, 6, 1}, {11, 3, 5, 1}, {2, 5, 6, 1}, {9, 5, 10, 1}},
			Height: 3, Lines: 2, Shown: 4, RowGap: 1}},
		{Rect{2, 3, 17, 1}, AlignCenter, buttons, FlowResult{
			Rects:  []Rect{{4, 3, 6, 1}, {11, 3, 5, 1}, {}, {}},
			Height: 1, Lines: 1, Shown: 2}},
		{Rect{5, 2, 10, 4}, AlignRight, mixed, FlowResult{
			Rects:  []Rect{{}, {7, 2, 3, 2}, {}, {11, 2, 4, 1}, {5, 4, 10, 2}, {}},
			Height: 4, Lines: 2, Shown: 3}},
		{Rect{5, 2, 10, 10}, AlignRight, mixed, FlowResult{
			Rects:  []Rect{{}, {7, 2, 3, 2}, {}, {11, 2, 4, 1}, {5, 6, 10, 3}, {14, 11, 1, 1}},
			Height: 10, Lines: 3, Shown: 4, RowGap: 2}},
	} {
		opts := FlowOptions{Gap: 1, RowGap: 2, Alignment: tc.align}
		got, err := Flow(tc.bounds, opts, tc.items...)
		check(t, err)
		if !reflect.DeepEqual(got, tc.want) {
			t.Fatalf("bounds %+v: got %+v, want %+v", tc.bounds, got, tc.want)
		}
	}
}

func TestFlowHit(t *testing.T) {
	r, err := Flow(Rect{5, 2, 10, 4}, FlowOptions{Gap: 1, RowGap: 2, Alignment: AlignRight},
		FlowItem{}, FlowItem{3, 2}, FlowItem{4, 1}, FlowItem{15, 3})
	check(t, err)
	for _, tc := range []struct{ x, y, want int }{
		{7, 2, 1}, {9, 3, 1}, {11, 2, 2}, {14, 5, 3},
		{0, 0, -1}, {6, 2, -1}, {10, 2, -1}, {11, 3, -1}, {15, 4, -1}, {5, 6, -1},
	} {
		i, ok := r.Hit(tc.x, tc.y)
		if ok != (tc.want >= 0) || ok && i != tc.want {
			t.Fatalf("Hit(%d,%d) = %d,%t, want %d", tc.x, tc.y, i, ok, tc.want)
		}
	}
}

func TestFlowLimits(t *testing.T) {
	bounds := Rect{1, 2, 65, 1}
	items := make([]FlowItem, 64)
	for i := range items {
		items[i] = FlowItem{1, 1}
	}
	got, err := Flow(bounds, FlowOptions{}, items...)
	check(t, err)
	if got.Shown != 64 || got.Rects[63] != (Rect{64, 2, 1, 1}) {
		t.Fatal(got)
	}
	for _, opts := range []FlowOptions{
		{Gap: -1}, {RowGap: -1}, {Gap: MaxAxis + 1}, {RowGap: MaxAxis + 1}, {Alignment: Alignment(3)},
	} {
		if _, err := Flow(bounds, opts, items...); err != ErrRange {
			t.Fatal(opts, err)
		}
	}
	for _, bad := range []FlowItem{{-1, 0}, {0, -1}, {MaxAxis + 1, 0}, {0, MaxAxis + 1}} {
		if _, err := Flow(Rect{}, FlowOptions{}, items[0], bad); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	for _, tc := range []struct {
		area  Rect
		count int
	}{
		{bounds, 0}, {bounds, 65}, {Rect{-1, 0, 1, 1}, 1}, {Rect{0, MaxAxis, 1, 1}, 1},
	} {
		if _, err := Flow(tc.area, FlowOptions{}, make([]FlowItem, tc.count)...); err != ErrRange {
			t.Fatal(tc, err)
		}
	}
}

func TestProjectComposition(t *testing.T) {
	s := surface(t)
	p := newTestPicker(t, []string{"Archive", "海 Project", "Tide"})
	theme := DefaultTheme()
	for _, size := range [][2]int{{80, 12}, {36, 18}, {1, 1}, {3, 2}, {64, 10}} {
		w, h := size[0], size[1]
		check(t, s.Resize(w, h))
		check(t, s.Clear(theme.BG))
		if s.Area() != (Rect{0, 0, w, h}) {
			t.Fatal(s.Area())
		}
		bands, err := s.Rows(s.Area(), 0, Flex(1), Fixed(1))
		check(t, err)
		if bands[1] != (Rect{0, h - 1, w, 1}) {
			t.Fatal(bands)
		}
		split := s.Columns
		if w < 60 {
			split = s.Rows
		}
		panes, err := split(bands[0], 1, Flex(2), Flex(3))
		check(t, err)
		list, err := s.TitledPanel(panes[0], "Projects", theme)
		check(t, err)
		details, err := s.TitledPanel(panes[1], "Details", theme)
		check(t, err)
		check(t, p.Draw(s, list, true, theme))
		_, err = s.Markdown(details, "# Preview\n\nBuild", 0, theme)
		check(t, err)
		check(t, s.Label(bands[1], "Select", AlignCenter, theme))
		view, err := s.Snapshot()
		check(t, err)
		if w >= 36 {
			for _, needle := range []string{"Projects", "海 Project", "Details", "Preview", "Build", "Select"} {
				if !strings.Contains(view, needle) {
					t.Fatalf("%q missing from\n%s", needle, view)
				}
			}
			r := sendEvent(t, p, Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: list.X + 1, Y: list.Y + 2})
			if r.Kind != PickChanged {
				t.Fatal(r)
			}
			if index, ok, err := p.Selected(); err != nil || !ok || index != 1 {
				t.Fatal(index, ok, err)
			}
		}
	}
}

func TestWidgetClipping(t *testing.T) {
	s := surface(t)
	th := DefaultTheme()
	areas, err := s.Columns(Rect{2, 1, 100, 100}, 1, Fixed(4), Percent(50), Flex(1))
	check(t, err)
	want := []Rect{{2, 1, 4, 7}, {7, 1, 18, 7}, {26, 1, 14, 7}}
	if !reflect.DeepEqual(areas, want) {
		t.Fatalf("got %v want %v", areas, want)
	}
	inside, err := s.TitledPanel(areas[1], "Title", th)
	check(t, err)
	if inside != (Rect{8, 2, 16, 5}) {
		t.Fatal(inside)
	}
	if n, err := s.Paragraph(inside, "a\nb", th); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	check(t, s.Button(areas[2], "Apply", true, th))
	check(t, s.Label(Rect{38, 0, 7, 1}, "XYmore", AlignLeft, th))
	check(t, s.Label(Rect{41, 1, 10, 10}, "outside", AlignLeft, th))
	if n, err := s.Markdown(areas[0], "a\nb", 99, th); err != nil || n != 0 {
		t.Fatal(n, err)
	}
	view, err := s.Snapshot()
	check(t, err)
	if !strings.HasPrefix(view, strings.Repeat(" ", 38)+"X…\n") || !strings.Contains(view, "Apply") || strings.Contains(view, "outside") {
		t.Fatal(view)
	}
}

func TestComponentValidation(t *testing.T) {
	s := surface(t)
	a := s.Area()
	th := DefaultTheme()
	for _, tracks := range [][]Track{nil, make([]Track, 65), {Percent(101)}, {Flex(65536)}, {Fixed(-1)}, {Flex(-1)}, {Percent(-1)}} {
		if _, err := s.Rows(a, 0, tracks...); err != ErrRange {
			t.Fatal(tracks, err)
		}
	}
	if _, err := s.Columns(a, -1, Flex(1)); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := s.Markdown(a, "text", -1, th); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := s.Paragraph(a, strings.Repeat("a", MaxText+1), th); err != ErrRange {
		t.Fatal(err)
	}
	if s.Label(a, "text", 3, th) != ErrRange || s.Button(Rect{X: -1}, "text", true, th) != ErrRange || s.Label(a, "\xff", AlignLeft, th) != ErrRange {
		t.Fatal("invalid label or rectangle")
	}
	th.Muted = 0x1000000
	if _, err := s.TitledPanel(a, "title", th); err != ErrRange {
		t.Fatal(err)
	}
	for _, labels := range [][]string{{"\xff"}, {"a\x00b"}, make([]string, 131073), {strings.Repeat("x", 16<<20)}} {
		if p, err := NewPicker(labels); p != nil || err != ErrRange {
			t.Fatalf("%d labels: %v", len(labels), err)
		}
		if p, err := NewMultiPicker(labels); p != nil || err != ErrRange {
			t.Fatalf("%d multi labels: %v", len(labels), err)
		}
	}
	p := newTestPicker(t, nil)
	for _, e := range []Event{{}, {Kind: Key, Rune: -1}, {Kind: Key, Rune: 0xd800}, {Kind: Key, Code: F12 + 1}, {Kind: Mouse, Button: WheelRight + 1}, {Kind: Mouse, X: -1}, {Kind: Mouse, Action: Move + 1}, {Kind: Key, Mods: 8}} {
		if _, err := p.Handle(e); err != ErrRange {
			t.Fatal(e, err)
		}
	}
}

func TestPickerDrawStyled(t *testing.T) {
	s := surface(t)
	area := Rect{3, 1, 32, 6}
	paper, err := ThemePreset(PresetPaper)
	check(t, err)
	fg, bg := Color(0x203785), Color(0xeceeff)
	sys := DesignSystem{Theme: &paper, Styles: map[DesignPart]StylePatch{
		PartField:  {FG: &fg, Opacity: 255},
		PartRow:    {BG: &bg, Opacity: 255},
		PartBody:   {Add: Italic},
		PartFooter: {FG: &fg, Opacity: 255},
	}}
	cell := func(x, y int) Cell {
		t.Helper()
		c, ok, err := s.CellAt(area.X+x, area.Y+y)
		check(t, err)
		if !ok {
			t.Fatal(x, y)
		}
		return c
	}
	for _, multi := range []bool{false, true} {
		makePicker, x := NewPicker, 2
		if multi {
			makePicker, x = NewMultiPicker, 6
		}
		p, err := makePicker([]string{"hidden", "東京", "東京 docs"})
		check(t, err)
		defer p.Close()
		if multi {
			check(t, p.SetChecked(0, true))
		}
		sendEvent(t, p, Event{Kind: Key, Rune: '東'})
		check(t, p.DrawStyled(s, area, StateFocused, sys))
		marker, err := sys.Style(PartMarker, StateFocused|StateSelected)
		check(t, err)
		marker.BG = bg
		if cell(0, 0).Style.FG != fg || cell(0, 1).Style != marker || cell(30, 1).Style.BG != bg || cell(x, 1).Text() != "東" || cell(x, 1).Style.Attrs&Italic == 0 {
			t.Fatal(multi, cell(0, 0), cell(0, 1), cell(30, 1), cell(x, 1))
		}
		if multi && cell(0, 5).Style.FG != fg {
			t.Fatal("missing footer style")
		}
		if _, _, ok, err := s.TextCursor(); err != nil || !ok {
			t.Fatal(ok, err)
		}
		check(t, s.Clear(0))
		check(t, p.DrawStyled(s, area, StateFocused|StateDisabled, sys))
		if _, _, ok, err := s.TextCursor(); err != nil || ok {
			t.Fatal(ok, err)
		}
		disabled := cell(0, 1)
		check(t, p.DrawStyled(s, area, StateDisabled, sys))
		if cell(0, 1) != disabled {
			t.Fatal("focus overrode disabled")
		}
		// Invalid paints cannot change the screen or the last mouse region.
		before, err := s.Snapshot()
		check(t, err)
		for _, state := range []DesignState{StateHovered, StateSelected, StatePressed, StateFocused | 32} {
			if err := p.DrawStyled(s, s.Area(), state, sys); err != ErrRange {
				t.Fatal(err)
			}
		}
		if err := p.DrawStyled(s, Rect{MaxAxis, 0, 1, 1}, 0, sys); err != ErrRange {
			t.Fatal(err)
		}
		if text, err := s.Snapshot(); err != nil || text != before {
			t.Fatal(err, text)
		}
		// The host can still send input after a disabled paint.
		r := sendEvent(t, p, Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: area.X + 2, Y: area.Y + 2})
		if r.Kind != PickChanged {
			t.Fatal(r)
		}
		if multi {
			if got, err := p.Checked(); err != nil || !reflect.DeepEqual(got, []uint32{0, 2}) {
				t.Fatal(got, err)
			}
		} else if r := sendEvent(t, p, Event{Kind: Key, Code: Enter}); r.Kind != PickChosen || r.Index != 2 {
			t.Fatal(r)
		}
		check(t, p.Draw(s, area, true, DefaultTheme()))
		if query, err := p.Query(); err != nil || query != "東" {
			t.Fatal(query, err)
		}
	}
}

func TestPickerDrawStyledLifetime(t *testing.T) {
	p, s := newTestPicker(t, []string{"build"}), surface(t)
	area := s.Area()
	sys := DesignSystem{}
	check(t, p.DrawStyled(s, area, 0, sys))
	check(t, s.Close())
	if err := p.DrawStyled(s, area, 0, sys); err != ErrClosed {
		t.Fatal(err)
	}
	check(t, p.Close())
	if err := p.DrawStyled(s, area, 0, sys); err != ErrPickerClosed {
		t.Fatal(err)
	}
}

func TestMultiPicker(t *testing.T) {
	p, err := NewMultiPicker([]string{"build", "海", "build", "a b"})
	check(t, err)
	defer p.Close()
	want := func(indices ...uint32) {
		t.Helper()
		got, err := p.Checked()
		if err != nil || !reflect.DeepEqual(got, indices) {
			t.Fatalf("checked %v, want %v, err %v", got, indices, err)
		}
	}
	send := func(code KeyCode, mods Modifiers) PickKind {
		t.Helper()
		return sendEvent(t, p, Event{Kind: Key, Code: code, Mods: mods}).Kind
	}
	want()
	check(t, p.SetChecked(3, true))
	check(t, p.SetChecked(3, true))
	send(Tab, 0)
	if i, ok, err := p.Selected(); err != nil || !ok || i != 1 {
		t.Fatal(i, ok, err)
	}
	send(Tab, Shift)
	if i, ok, err := p.Selected(); err != nil || !ok || i != 0 {
		t.Fatal(i, ok, err)
	}
	want(0, 1, 3)
	sendEvent(t, p, Event{Kind: Key, Rune: 'U'})
	if n, err := p.Count(); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	toggle := Event{Kind: Key, Rune: 't', Mods: Ctrl}
	sendEvent(t, p, toggle)
	want(0, 1, 2, 3)
	sendEvent(t, p, toggle)
	want(1, 3)
	check(t, p.SetChecked(3, false))
	if yes, err := p.IsChecked(1); err != nil || !yes {
		t.Fatal(yes, err)
	}
	if k := send(Enter, 0); k != PickConfirmed {
		t.Fatal(k)
	}
	want(1)
	check(t, p.Reset())
	want()
	sendEvent(t, p, Event{Kind: Key, Rune: ' '})
	if k := send(Enter, 0); k != PickConfirmed {
		t.Fatal(k)
	}
	want(3)
	check(t, p.Reset())
	s := surface(t)
	check(t, p.Draw(s, s.Area(), true, DefaultTheme()))
	sendEvent(t, p, Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 2, Y: 2})
	want(1)
	send(Down, Shift)
	want(1, 2)
	send(Up, Shift)
	want(1)
	send(F2, 0)
	want()
	if k := send(Escape, 0); k != PickCancelled {
		t.Fatal(k)
	}
}

func TestMultiPickerBounds(t *testing.T) {
	invalid := func(p *Picker, index int, want error) {
		t.Helper()
		if err := p.SetChecked(index, true); err != want {
			t.Fatal(index, err)
		}
		if yes, err := p.IsChecked(index); yes || err != want {
			t.Fatal(index, yes, err)
		}
	}
	single := newTestPicker(t, []string{"one"})
	invalid(single, 0, ErrRange)
	if got, err := single.Checked(); got != nil || err != ErrRange {
		t.Fatal(got, err)
	}
	empty, err := NewMultiPicker(nil)
	check(t, err)
	defer empty.Close()
	invalid(empty, 0, ErrRange)
	if k := sendEvent(t, empty, Event{Kind: Key, Code: Enter}).Kind; k != PickIgnored {
		t.Fatal(k)
	}

	const limit = 131072
	p, err := NewMultiPicker(make([]string, limit))
	check(t, err)
	defer p.Close()
	alias := *p
	for _, i := range []int{-1, limit, int(^uint(0) >> 1)} {
		invalid(p, i, ErrRange)
	}
	check(t, alias.SetChecked(limit-1, true))
	out, err := p.Checked()
	check(t, err)
	if !reflect.DeepEqual(out, []uint32{limit - 1}) {
		t.Fatal(out)
	}
	out[0] = 0
	if yes, err := alias.IsChecked(limit - 1); err != nil || !yes {
		t.Fatal(yes, err)
	}
	check(t, p.Close())
	invalid(&alias, 0, ErrPickerClosed)
	if got, err := alias.Checked(); got != nil || err != ErrPickerClosed {
		t.Fatal(got, err)
	}
}

func TestPickerLargeUnicodePaste(t *testing.T) {
	labels := make([]string, 100000)
	for i := range labels {
		labels[i] = "Project"
	}
	labels[81], labels[99999] = "海 Build", "海 Build"
	p := newTestPicker(t, labels)
	labels[81] = "changed"
	if n, err := p.Count(); err != nil || n != len(labels) {
		t.Fatal(n, err)
	}
	var parser Parser
	var result PickResult
	feed := func(input string) {
		parser.Feed([]byte(input), func(e Event) { result = sendEvent(t, p, e) })
	}
	feed("\x1b[200~海 b")
	if q, err := p.Query(); err != nil || q != "" {
		t.Fatal(q, err)
	}
	feed("\x1b[201~")
	if result.Kind != PickChanged {
		t.Fatal(result)
	}
	if n, err := p.Count(); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	if i, ok, err := p.Selected(); err != nil || !ok || i != 81 {
		t.Fatal(i, ok, err)
	}
	feed("\x1b[B\r")
	if result != (PickResult{Kind: PickChosen, Index: 99999}) {
		t.Fatal(result)
	}
	for _, bad := range []string{"\xff", "\r", strings.Repeat("a", 1025)} {
		feed("\x1b[200~" + bad + "\x1b[201~")
		if result.Kind != PickRejected {
			t.Fatal(result)
		}
		feed("\r")
		if result.Kind != PickRejected {
			t.Fatal("stale selection after rejected paste", result)
		}
	}
	query, err := p.Query()
	check(t, err)
	check(t, p.Reset())
	if query != "海 b" {
		t.Fatal(query)
	}
	if q, err := p.Query(); err != nil || q != "" {
		t.Fatal(q, err)
	}
	if n, err := p.Count(); err != nil || n != 100000 {
		t.Fatal(n, err)
	}
}

func TestPickerWordEditingRefilters(t *testing.T) {
	p := newTestPicker(t, []string{"build docs", "build app"})
	var parser Parser
	parser.Feed([]byte("build app"), func(e Event) { sendEvent(t, p, e) })
	if n, err := p.Count(); err != nil || n != 1 {
		t.Fatal(n, err)
	}
	for _, e := range []Event{
		{Kind: Key, Code: Left, Mods: Alt | Shift},
		{Kind: Key, Code: Delete, Mods: Ctrl},
	} {
		if got := sendEvent(t, p, e); got.Kind != PickChanged {
			t.Fatal(e, got)
		}
	}
	if q, err := p.Query(); err != nil || q != "build " {
		t.Fatal(q, err)
	}
	if n, err := p.Count(); err != nil || n != 2 {
		t.Fatal(n, err)
	}
}

func TestPickerEmptyAndEventEncoding(t *testing.T) {
	s := surface(t)
	p := newTestPicker(t, nil)
	check(t, p.Draw(s, s.Area(), false, DefaultTheme()))
	if text, err := s.Snapshot(); err != nil || !strings.Contains(text, "No matches") {
		t.Fatal(text, err)
	}
	if _, ok, err := p.Selected(); err != nil || ok {
		t.Fatal(ok, err)
	}
	if sendEvent(t, p, Event{Kind: Key, Code: Enter}).Kind != PickIgnored || sendEvent(t, p, Event{Kind: Key, Code: Escape}).Kind != PickCancelled {
		t.Fatal("empty picker accepted a choice")
	}
	for _, e := range []Event{
		{Kind: Key, Code: Char, Rune: '🌊', Mods: Ctrl | Alt},
		{Kind: Mouse, Button: WheelDown, Action: Press, Mods: Shift, X: 300, Y: 256},
		{Kind: Focus, Focused: true}, {Kind: PasteBegin}, {Kind: PasteByte, Byte: 0xff}, {Kind: PasteEnd},
	} {
		raw, err := encodeEvent(e)
		check(t, err)
		if got := decodeEvent(decodeWords(&raw)); got != e {
			t.Fatalf("got %+v want %+v", got, e)
		}
	}
}

func TestPickerAliasesAndConcurrentClose(t *testing.T) {
	s := surface(t)
	p := newTestPicker(t, []string{"a", "b"})
	alias := *p
	copySurface := *s
	var wg, ready sync.WaitGroup
	ready.Add(4)
	start := make(chan struct{})
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			<-start
			for j := 0; j < 100; j++ {
				if j == 50 {
					ready.Done()
				}
				if err := alias.Draw(&copySurface, Rect{0, 0, 10, 5}, true, DefaultTheme()); err != nil && err != ErrClosed && err != ErrPickerClosed {
					t.Error(err)
				}
				if _, err := p.Handle(Event{Kind: Key, Code: Down}); err != nil && err != ErrPickerClosed {
					t.Error(err)
				}
				_, _ = p.Query()
				_ = alias.Reset()
			}
		}()
	}
	close(start)
	ready.Wait()
	check(t, s.Close())
	check(t, p.Close())
	wg.Wait()
	check(t, alias.Close())
	if _, err := alias.Query(); err != ErrPickerClosed {
		t.Fatal(err)
	}
	if err := p.Reset(); err != ErrPickerClosed {
		t.Fatal(err)
	}
	if a := s.Area(); a != (Rect{}) {
		t.Fatal(a)
	}
	var empty *Picker
	if _, err := empty.Count(); err != ErrPickerClosed {
		t.Fatal(err)
	}
	check(t, empty.Close())
}

func TestDivergingBars(t *testing.T) {
	s := surface(t)
	area := Rect{X: 37, Y: 1, Width: 8, Height: 20}
	bars := []Bar{{Up: 10, Down: 5}, {Down: 2}, {Up: 1, Down: 1, Muted: true}, {}}
	i := 1
	opts := BarOptions{Selected: &i, Logarithmic: true, Monochrome: true}
	plot, err := s.DivergingBars(area, bars, opts)
	check(t, err)
	if plot.Area != (Rect{X: 37, Y: 1, Width: 3, Height: 7}) || plot.Columns != 3 || plot.Count != 4 || plot.Axis != 4 {
		t.Fatal(plot)
	}
	if first, end, ok := plot.At(37, 4); !ok || first != 0 || end != 2 {
		t.Fatal(first, end, ok)
	}
	if band, ok := plot.Band(1); !ok || band != (Rect{X: 37, Y: 1, Width: 1, Height: 7}) {
		t.Fatal(band, ok)
	}
	if _, _, ok := plot.At(-1, 4); ok {
		t.Fatal("negative coordinate")
	}
	if _, ok := plot.Band(4); ok {
		t.Fatal("invalid source index")
	}
	text, err := s.Snapshot()
	check(t, err)
	if !strings.Contains(text, "◆x·") {
		t.Fatal(text)
	}
	for _, bad := range []int{-1, 4} {
		i = bad
		if _, err := s.DivergingBars(area, bars, opts); err != ErrRange {
			t.Fatal(err)
		}
	}
	if _, err := s.DivergingBars(area, make([]Bar, 131073), BarOptions{}); err != ErrRange {
		t.Fatal(err)
	}
	empty, err := s.DivergingBars(area, nil, BarOptions{})
	check(t, err)
	if _, _, ok := empty.At(37, 4); ok {
		t.Fatal(empty)
	}
	check(t, s.Close())
	if _, err := s.DivergingBars(area, nil, BarOptions{}); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestColorScaleAndInk(t *testing.T) {
	stops := []Color{0, 0xffffff}
	got, err := ColorScale(stops, 3)
	if err != nil || !reflect.DeepEqual(got, []Color{0, 0x636363, 0xffffff}) {
		t.Fatal(got, err)
	}
	if one, err := ColorScale(stops, 1); err != nil || !reflect.DeepEqual(one, stops[:1]) {
		t.Fatal(one, err)
	}
	got, err = ColorScale([]Color{0x123456, 0xabcdef, 0x010203}, 5)
	check(t, err)
	if got[0] != 0x123456 || got[2] != 0xabcdef || got[4] != 0x010203 {
		t.Fatal(got)
	}
	for _, test := range []struct {
		a, b  Color
		mode  Mode
		ratio float64
	}{
		{0, 0xffffff, RGB, 21}, {0x111111, 0x121212, Indexed, 1}, {0, 0xffffff, Mono, 0},
	} {
		v, ok, err := ContrastRatio(test.a, test.b, test.mode)
		if err != nil || ok != (test.ratio != 0) || v != test.ratio {
			t.Fatal(test, v, ok, err)
		}
	}
	for _, test := range []struct {
		bg   Color
		mode Mode
		want Color
	}{
		{0x202030, RGB, 0xffffff}, {0x757575, RGB, 0xffffff}, {0x757575, Indexed, 0}, {0, Mono, 0},
	} {
		if c, err := Ink(test.bg, 0, 0xffffff, test.mode); err != nil || c != test.want {
			t.Fatal(test, c, err)
		}
	}
	if c, err := Ink(0xffffff, 0x111111, 0x121212, Indexed); err != nil || c != 0x111111 {
		t.Fatal(c, err)
	}
	for _, test := range []struct {
		stops []Color
		size  int
	}{
		{nil, 1}, {make([]Color, 257), 2}, {[]Color{1 << 24}, 1}, {stops, 0}, {stops, 65537},
	} {
		if _, err := ColorScale(test.stops, test.size); err != ErrRange {
			t.Fatal(err)
		}
	}
	for _, test := range []struct {
		color Color
		mode  Mode
	}{{1 << 24, RGB}, {0, 3}} {
		if _, err := Ink(0, 0, test.color, test.mode); err != ErrRange {
			t.Fatal(err)
		}
		if _, _, err := ContrastRatio(0, test.color, test.mode); err != ErrRange {
			t.Fatal(err)
		}
	}
}

func TestWrappedText(t *testing.T) {
	const code = "start\r\n  a  b\n\r海e\u0301\r"
	for _, v := range []struct {
		text         string
		width, limit int
		wrap         Wrap
		want         int
	}{
		{"", 3, MaxText, WrapWord, 0}, {"a b", 0, MaxText, WrapWord, 0}, {"text", 5, 0, WrapWord, 0},
		{"ab   cd", 3, MaxText, WrapWord, 2}, {"ab   cd", 3, MaxText, WrapGlyph, 3},
		{"手順 CLIを開く", 8, MaxText, WrapWord, 3}, {"手順 CLIを開く", 8, MaxText, WrapProse, 2},
		{code, 3, MaxText, WrapGlyph, 6}, {code, 3, 2, WrapGlyph, 2}, {"海\r\n", 1, MaxText, WrapGlyph, 1}, {"海\r\n", 1, MaxText, WrapWord, 1},
	} {
		if n, err := WrappedHeight(v.text, v.width, v.limit, v.wrap); err != nil || n != v.want {
			t.Fatal(v, n, err)
		}
	}
	s := surface(t)
	check(t, s.Fill(0, 0, 40, 8, '.', Style{}))
	area := Rect{X: 37, Y: 2, Width: 12, Height: 6}
	style := Style{FG: 0x123456, BG: 0xabcdef, Attrs: Bold | Underline}
	n, err := s.WrappedText(area, code, 2, WrapGlyph, style)
	if err != nil || n != 4 {
		t.Fatal(n, err)
	}
	text, err := s.Snapshot()
	check(t, err)
	lines := strings.Split(text, "\n")
	for i, want := range []string{".  a", ".  b", "....", ".海e\u0301", "...."} {
		if !strings.HasSuffix(lines[i+2], want) {
			t.Fatal(text)
		}
	}
	if c, ok, err := s.CellAt(37, 5); err != nil || !ok || c.Style != style || c.Width != 2 {
		t.Fatal(c, ok, err)
	}
	if n, err := s.WrappedText(Rect{Width: 1, Height: 1}, "海", 0, WrapGlyph, style); err != nil || n != 1 {
		t.Fatal(n, err)
	}
	if c, ok, err := s.CellAt(0, 0); err != nil || !ok || c.Text() != "…" {
		t.Fatal(c, ok, err)
	}
	max := int64(1<<32 - 1)
	if n, err := s.WrappedText(area, code, int(max), WrapWord, style); err != nil || n != 0 {
		t.Fatal(n, err)
	}
	for _, v := range []struct {
		text string
		rows int
		wrap Wrap
	}{
		{"ok", -1, WrapWord}, {"ok", int(max + 1), WrapWord}, {"ok", 1, WrapNone}, {"ok", 1, Wrap(4)}, {"\xff", 0, WrapWord},
		{strings.Repeat("x", MaxText+1), 0, WrapWord},
	} {
		if _, err := WrappedHeight(v.text, 1, v.rows, v.wrap); err != ErrRange {
			t.Fatal(err)
		}
		if _, err := s.WrappedText(area, v.text, v.rows, v.wrap, style); err != ErrRange {
			t.Fatal(err)
		}
	}
	if _, err := WrappedHeight(code, MaxAxis+1, 1, WrapWord); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := s.WrappedText(area, code, 1, WrapWord, Style{FG: 1 << 24}); err != ErrRange {
		t.Fatal(err)
	}
	check(t, s.Close())
	if _, err := s.WrappedText(area, code, 1, WrapWord, style); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestPlacePopup(t *testing.T) {
	bounds := Rect{2, 3, 22, 10}
	corner := Rect{20, 11, 3, 1}
	for _, tc := range []struct {
		anchor Rect
		opts   PopupOptions
		area   Rect
		side   PopupSide
	}{
		{corner, PopupOptions{Width: 9, Height: 4}, Rect{15, 7, 9, 4}, PopupAbove},
		{corner, PopupOptions{Width: 9, Height: 4, Gap: 1, Policy: PopupFixedSide}, Rect{}, PopupBelow},
		{corner, PopupOptions{Width: 6, Height: 4, Gap: 1, Side: PopupRightOf, Align: PopupEnd}, Rect{13, 8, 6, 4}, PopupLeftOf},
		{Rect{3, 6, 3, 3}, PopupOptions{Width: 9, Height: 5, Gap: 1, Align: PopupCenter, Policy: PopupAround}, Rect{7, 5, 9, 5}, PopupRightOf},
		// Center on the clipped eight-cell anchor, biasing odd slack to the left.
		{Rect{0, 4, 10, 1}, PopupOptions{Width: 3, Height: 2, Align: PopupCenter}, Rect{4, 5, 3, 2}, PopupBelow},
		// A tie keeps the preferred side. Oversized requests shrink to fit.
		{Rect{10, 7, 3, 2}, PopupOptions{Width: MaxAxis, Height: 8, Side: PopupAbove}, Rect{2, 3, 22, 4}, PopupAbove},
		{Rect{0, 0, 2, 3}, PopupOptions{Width: 4, Height: 1, Side: PopupLeftOf}, Rect{}, PopupLeftOf},
		{corner, PopupOptions{Width: 0, Height: 4}, Rect{}, PopupBelow},
	} {
		got, visible, err := PlacePopup(bounds, tc.anchor, tc.opts)
		if err != nil || visible != (tc.area != Rect{}) || got.Area != tc.area || got.Side != tc.side {
			t.Fatal(tc, got, visible, err)
		}
	}
	for _, bad := range []PopupOptions{
		{Width: -1}, {Height: MaxAxis + 1}, {Gap: MaxAxis + 1}, {Side: 4}, {Align: 3}, {Policy: 3},
	} {
		if _, _, err := PlacePopup(bounds, corner, bad); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	for _, bad := range []Rect{{X: -1}, {X: MaxAxis, Width: 1}, {Y: MaxAxis, Height: 1}} {
		if _, _, err := PlacePopup(bounds, bad, PopupOptions{}); err != ErrRange {
			t.Fatal(bad, err)
		}
		if _, _, err := PlacePopup(bad, corner, PopupOptions{}); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
}

func TestStyledFormControls(t *testing.T) {
	s := surface(t)
	check(t, s.SetMode(Mono))
	cell := func(x, y int) Cell {
		t.Helper()
		c, ok, err := s.CellAt(x, y)
		if err != nil || !ok {
			t.Fatal(x, y, err)
		}
		return c
	}
	style := Style{FG: 0xaabbcc, BG: 0x203040, Attrs: Bold | Italic}
	check(t, s.LabelStyle(Rect{37, 0, 8, 2}, "海港", AlignRight, style))
	if c := cell(37, 0); c.Text() != "海" || c.Style != style || c.Width != 2 {
		t.Fatal(c)
	}
	if c := cell(39, 0); c.Text() != "…" || c.Style != style {
		t.Fatal(c)
	}
	check(t, s.LabelStyle(Rect{1, 1, 5, 1}, "e\u0301", AlignRight, style))
	if c := cell(5, 1); c.Text() != "e\u0301" || c.Style != style {
		t.Fatal(c)
	}

	theme := DefaultTheme()
	box := Rect{0, 2, 7, 2}
	button := Rect{0, 4, 10, 3}
	for state, want := range []Attrs{0, Bold | Reverse, Bold | Reverse | Underline, Dim} {
		check(t, s.ButtonState(button, "保存", ButtonState(state), theme))
		check(t, s.Checkbox(box, "自動", true, ButtonState(state), theme))
		if c := cell(3, 5); c.Text() != "保" || c.Style.Attrs != want {
			t.Fatal(state, c)
		}
		for x, text := range map[int]string{0: "[", 1: "x", 2: "]", 4: "自", 6: "…"} {
			if c := cell(x, 2); c.Text() != text || c.Style.Attrs != want {
				t.Fatal(x, state, c)
			}
		}
		if c := cell(0, 3); c.Style.Attrs != 0 || c.Text() != " " {
			t.Fatal("checkbox painted a second row", c)
		}
		frame(t, s)
		if state < 2 {
			check(t, s.Button(button, "保存", state == 1, theme))
			if len(frame(t, s)) != 0 {
				t.Fatal("legacy button changed")
			}
		}
	}
	for _, checked := range []bool{true, false} {
		check(t, s.Checkbox(Rect{39, 7, 9, 1}, "", checked, ButtonNormal, theme))
		if c := cell(39, 7); c.Text() != map[bool]string{true: "x", false: "-"}[checked] {
			t.Fatal(c)
		}
	}
}

func TestFormControlValidation(t *testing.T) {
	s := surface(t)
	a, th := s.Area(), DefaultTheme()
	frame(t, s)
	for _, err := range []error{
		s.ButtonState(a, "a", 4, th),
		s.ButtonState(a, "a", ButtonFocused, Theme{Edge: 1 << 24}),
		s.Checkbox(a, "b", true, ButtonDisabled+1, th),
		s.Checkbox(a, "\xff", false, ButtonNormal, th),
		s.LabelStyle(a, "label", AlignRight+1, Style{}),
		s.LabelStyle(a, "label", AlignLeft, Style{FG: 1 << 24}),
		s.LabelStyle(a, "label", AlignLeft, Style{Attrs: 64}),
		s.LabelStyle(Rect{X: -1}, "label", AlignCenter, Style{}),
	} {
		if err != ErrRange {
			t.Fatal(err)
		}
	}
	if len(frame(t, s)) != 0 {
		t.Fatal("invalid draw changed the frame")
	}
	check(t, s.Close())
	if s.ButtonState(a, "a", ButtonNormal, th) != ErrClosed || s.Checkbox(a, "a", true, ButtonNormal, th) != ErrClosed || s.LabelStyle(a, "a", AlignCenter, Style{}) != ErrClosed {
		t.Fatal("closed surface accepted a form control")
	}
}

func requireContrast(t *testing.T, fg, bg Color, minimum float64) {
	t.Helper()
	for _, mode := range []Mode{RGB, Indexed} {
		ratio, known, err := ContrastRatio(fg, bg, mode)
		if err != nil || !known || ratio < minimum {
			t.Fatalf("#%06x on #%06x in mode %d: %.4f, want >= %.1f (known=%t, err=%v)", fg, bg, mode, ratio, minimum, known, err)
		}
	}
}

func TestThemeFromColors(t *testing.T) {
	s := surface(t)
	for _, tc := range []struct {
		bg, fg, accent Color
		high           bool
	}{
		{0x101820, 0x101820, 0x101820, false},
		{0, 0xffffff, 0x7cfff6, true},
		{0xffffff, 0x333333, 0x007acc, true},
	} {
		th, err := ThemeFromColors(tc.bg, tc.fg, tc.accent, tc.high)
		check(t, err)
		if th.BG != tc.bg {
			t.Fatalf("changed background %#x to %#x", tc.bg, th.BG)
		}
		minimum := 4.5
		if tc.high {
			minimum = 7
			requireContrast(t, th.Edge, th.BG, 3)
			check(t, s.ButtonState(Rect{Width: 5, Height: 1}, "x", ButtonDisabled, th))
			c, ok, err := s.CellAt(2, 0)
			if err != nil || !ok || c.Text() != "x" || c.Style.Attrs&Dim != 0 {
				t.Fatal("disabled high-contrast text", c, err)
			}
		}
		for _, fg := range []Color{th.FG, th.Accent, th.Muted} {
			requireContrast(t, fg, th.BG, minimum)
			requireContrast(t, fg, th.Selected, minimum)
		}
		requireContrast(t, th.Accent, th.Edge, 3)
	}
	for _, colors := range [][3]Color{
		{1 << 24, 0, 0}, {0, 1 << 24, 0}, {0, 0, 1 << 24}, {0x808080, 0, 0xffffff},
	} {
		if th, err := ThemeFromColors(colors[0], colors[1], colors[2], true); err != ErrRange || th != (Theme{}) {
			t.Fatal(colors, th, err)
		}
	}
}

func TestLightThemeMarkdownAndDiff(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(80, 8))
	theme := HighContrastLight()
	// Inspect real cells, including syntax inks and selected change rows.
	verify := func(words ...string) {
		t.Helper()
		snap, err := s.Snapshot()
		check(t, err)
		for _, word := range words {
			if !strings.Contains(snap, word) {
				t.Fatalf("missing %q in %q", word, snap)
			}
		}
		w, h := s.Size()
		for y := 0; y < h; y++ {
			for x := 0; x < w; x++ {
				cell, ok, err := s.CellAt(x, y)
				check(t, err)
				r := cell.Runes[0]
				// The sample is ASCII. Skip spaces and decorative dividers.
				if ok && r >= '!' && r <= '~' {
					requireContrast(t, cell.Style.FG, cell.Style.BG, 7)
				}
			}
		}
	}
	_, err := s.Markdown(s.Area(), "# Build\n## Tasks\n> Read [help](docs) or `logs`\n```go\nfunc run() { log(42, \"ok\") } // note\n```", 0, theme)
	check(t, err)
	verify("Tasks", "logs", "run", "note")
	v, err := NewDiffView("--- a/main.go\n+++ b/main.go\n@@ -1 +1 @@\n-old\n+new\n")
	check(t, err)
	defer v.Close()
	for _, split := range []bool{false, true} {
		check(t, s.Clear(theme.BG))
		check(t, v.SetSplit(split))
		if ok, err := v.SelectRow(2); err != nil || !ok {
			t.Fatal(ok, err)
		}
		check(t, v.Draw(s, s.Area(), theme))
		verify("old", "new")
	}
}

func wantConfirmation(t *testing.T, p *Picker, want PickConfirmation) {
	t.Helper()
	got, err := p.Confirmation()
	check(t, err)
	can, err := p.CanConfirm()
	check(t, err)
	ready := want == ConfirmCurrent || want == ConfirmChecked
	if got != want || can != ready || got.CanConfirm() != ready {
		t.Fatalf("confirmation=%d enabled=%t, want %d enabled=%t", got, can, want, ready)
	}
}

func TestPickerConfirmation(t *testing.T) {
	s := surface(t)
	p := newTestPicker(t, []string{"Release", "Release"})
	wantConfirmation(t, p, ConfirmCurrent) // Headless use before the first draw.
	area := Rect{Width: 18, Height: 1}
	draw := func() { t.Helper(); check(t, p.Draw(s, area, true, DefaultTheme())) }
	draw()
	before, err := s.Snapshot()
	check(t, err)
	sendEvent(t, p, Event{Kind: Key, Code: Down})
	wantConfirmation(t, p, ConfirmStale)
	enter := Event{Kind: Key, Code: Enter}
	if r := sendEvent(t, p, enter); r.Kind != PickIgnored {
		t.Fatal(r)
	}
	draw()
	after, err := s.Snapshot()
	check(t, err)
	if before != after {
		t.Fatal("duplicate labels should look identical")
	}
	wantConfirmation(t, p, ConfirmCurrent)
	if r := sendEvent(t, p, enter); r.Kind != PickChosen || r.Index != 1 {
		t.Fatal(r)
	}

	sendEvent(t, p, Event{Kind: PasteBegin})
	sendEvent(t, p, Event{Kind: PasteByte, Byte: 'z'})
	wantConfirmation(t, p, ConfirmPendingPaste)
	sendEvent(t, p, Event{Kind: PasteEnd})
	wantConfirmation(t, p, ConfirmNoMatches)
	sendEvent(t, p, Event{Kind: PasteBegin})
	sendEvent(t, p, Event{Kind: PasteByte, Byte: 0})
	sendEvent(t, p, Event{Kind: PasteEnd})
	wantConfirmation(t, p, ConfirmRejected)

	wide := newTestPicker(t, []string{"海"})
	check(t, wide.Draw(s, Rect{Width: 1, Height: 3}, true, DefaultTheme()))
	wantConfirmation(t, wide, ConfirmUnreadable)
	check(t, wide.Draw(s, Rect{Width: 5, Height: 1}, true, DefaultTheme()))
	wantConfirmation(t, wide, ConfirmTooSmall)
	check(t, p.Close())
	if result, err := p.Confirmation(); err != ErrPickerClosed || result != ConfirmInvalid || result.CanConfirm() {
		t.Fatal(result, err)
	}
	if can, err := p.CanConfirm(); err != ErrPickerClosed || can {
		t.Fatal(can, err)
	}
}

func TestMultiPickerConfirmation(t *testing.T) {
	s := surface(t)
	p, err := NewMultiPicker([]string{"docs", "build"})
	check(t, err)
	defer p.Close()
	wantConfirmation(t, p, ConfirmCurrent)
	if indices, err := p.Checked(); err != nil || len(indices) != 0 {
		t.Fatal(indices, err)
	}
	check(t, p.SetChecked(0, true))
	sendEvent(t, p, Event{Kind: Key, Rune: 'z'})
	check(t, p.DrawStyled(s, s.Area(), StateDisabled, DesignSystem{}))
	if _, ok, err := p.Selected(); err != nil || ok {
		t.Fatal(ok, err)
	}
	wantConfirmation(t, p, ConfirmChecked) // Disabled is paint-only.
	sendEvent(t, p, Event{Kind: PasteBegin})
	wantConfirmation(t, p, ConfirmPendingPaste)
	sendEvent(t, p, Event{Kind: PasteEnd})
	wantConfirmation(t, p, ConfirmChecked)
	if r := sendEvent(t, p, Event{Kind: Key, Code: Enter}); r.Kind != PickConfirmed {
		t.Fatal(r)
	}
	if indices, err := p.Checked(); err != nil || !reflect.DeepEqual(indices, []uint32{0}) {
		t.Fatal(indices, err)
	}
}

func TestMultiPickerReview(t *testing.T) {
	s := surface(t)
	p, err := NewMultiPicker([]string{"docs", "build", "docs"})
	check(t, err)
	defer p.Close()
	alias := *p
	wantReview := func(want bool) {
		t.Helper()
		if got, err := alias.Reviewing(); err != nil || got != want {
			t.Fatalf("reviewing=%t, want %t, err=%v", got, want, err)
		}
	}
	press := func(code KeyCode, want PickKind) {
		t.Helper()
		if r := sendEvent(t, p, Event{Kind: Key, Code: code}); r.Kind != want {
			t.Fatalf("key %d: got %v, want %v", code, r, want)
		}
	}
	check(t, p.SetChecked(2, true))
	check(t, p.SetChecked(0, true))
	sendEvent(t, p, Event{Kind: Key, Rune: 'b'})
	check(t, p.Draw(s, s.Area(), true, DefaultTheme()))
	press(F3, PickIgnored)
	wantReview(false)
	check(t, alias.SetReviewEnabled(true))
	press(F3, PickChanged)
	wantReview(true)
	wantConfirmation(t, p, ConfirmStale)
	press(Enter, PickIgnored)
	check(t, p.DrawStyled(s, s.Area(), StateFocused, DesignSystem{}))
	if text, err := s.Snapshot(); err != nil || !strings.Contains(text, "Review") {
		t.Fatal(text, err)
	}
	press(F2, PickChanged)
	if i, ok, err := p.Selected(); err != nil || !ok || i != 0 {
		t.Fatal(i, ok, err)
	}
	press(Escape, PickChanged)
	wantReview(false)
	if query, err := p.Query(); err != nil || query != "b" {
		t.Fatal(query, err)
	}
	if i, ok, err := p.Selected(); err != nil || !ok || i != 1 {
		t.Fatal(i, ok, err)
	}
	press(Enter, PickIgnored)
	check(t, p.Draw(s, s.Area(), true, DefaultTheme()))
	press(Enter, PickConfirmed)
	if chosen, err := p.Checked(); err != nil || !reflect.DeepEqual(chosen, []uint32{2}) {
		t.Fatal(chosen, err)
	}
	press(F3, PickChanged)
	check(t, p.SetChecked(2, true))
	wantReview(true)
	check(t, p.SetReviewEnabled(false))
	wantReview(false)
	press(Enter, PickIgnored)
}

func TestPickerReviewErrors(t *testing.T) {
	wantError := func(p *Picker, want error) {
		t.Helper()
		if err := p.SetReviewEnabled(true); err != want {
			t.Fatal(err)
		}
		if open, err := p.Reviewing(); err != want || open {
			t.Fatal(open, err)
		}
	}
	wantError(newTestPicker(t, []string{"docs"}), ErrRange)
	wantError(nil, ErrPickerClosed)
	wantError(&Picker{}, ErrPickerClosed)
	p, err := NewMultiPicker(nil)
	check(t, err)
	alias := *p
	check(t, p.Close())
	wantError(&alias, ErrPickerClosed)
}
