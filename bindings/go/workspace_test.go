//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"reflect"
	"strings"
	"testing"
)

func TestDesignSystemStyleSpacing(t *testing.T) {
	var sys DesignSystem
	harbor, err := ThemePreset(PresetHarbor)
	check(t, err)
	body, err := sys.Style(PartBody, 0)
	check(t, err)
	if body != (Style{FG: harbor.FG, BG: harbor.BG}) {
		t.Fatal(body)
	}
	for part := PartBody; part <= PartFooter; part++ {
		_, err = sys.Style(part, StateSelected|StateFocused)
		check(t, err)
	}
	for density, want := range map[Density][2]int{
		DensityRegular: {1, 2}, DensityCompact: {0, 1}, DensitySpacious: {2, 3},
	} {
		sys.Density = density
		inset, gap, err := sys.Spacing(80)
		check(t, err)
		if [2]int{inset, gap} != want {
			t.Fatal(density, inset, gap)
		}
	}
	zero, five := 0, 5
	paper, err := ThemePreset(PresetPaper)
	check(t, err)
	tint := Color(0x312051)
	sys = DesignSystem{Theme: &paper, InsetCells: &zero, GapCells: &five, Styles: map[DesignPart]StylePatch{
		PartTitle: {FG: &tint, Opacity: 255, Remove: Bold | Underline, Add: Bold | Italic},
		PartBody:  {Add: Strike},
	}}
	title, err := sys.Style(PartTitle, StateSelected|StateFocused)
	check(t, err)
	if title != (Style{FG: tint, BG: paper.Selected, Attrs: Bold | Italic}) {
		t.Fatal(title)
	}
	body, err = sys.Style(PartBody, 0)
	check(t, err)
	if body != (Style{FG: paper.FG, BG: paper.BG, Attrs: Strike}) {
		t.Fatal(body)
	}
	if i, g, e := sys.Spacing(80); i != 0 || g != 5 || e != nil {
		t.Fatal(i, g, e)
	}
	if i, g, e := sys.Spacing(3); i != 0 || g != 1 || e != nil {
		t.Fatal(i, g, e)
	}
}

func TestWorkspaceSplit(t *testing.T) {
	var sys DesignSystem
	area := Rect{3, 2, 80, 9}
	panes, err := sys.Split(area, WorkspaceOptions{})
	check(t, err)
	if panes != (Workspace{List: Rect{3, 2, 32, 9}, Detail: Rect{37, 2, 46, 9}, HasDetail: true}) {
		t.Fatal(panes)
	}
	area.Width--
	panes, err = sys.Split(area, WorkspaceOptions{})
	check(t, err)
	if panes.List != area || panes.HasDetail {
		t.Fatal(panes)
	}
	panes, err = sys.Split(area, WorkspaceOptions{DetailOnly: true})
	check(t, err)
	if panes.List.Width != 0 || !panes.HasDetail || panes.Detail != area {
		t.Fatal(panes)
	}
	options := DefaultWorkspaceOptions()
	options.Breakpoint, options.Percent = 0, 0
	panes, err = sys.Split(area, options)
	check(t, err)
	if panes.List.Width != 30 || !panes.HasDetail {
		t.Fatal(panes)
	}
	options.Percent = 101
	if _, err = sys.Split(area, options); err != ErrRange {
		t.Fatal(err)
	}
	if _, err = sys.Split(Rect{MaxAxis, 0, 1, 1}, WorkspaceOptions{}); err != ErrRange {
		t.Fatal(err)
	}
}

func TestWorkspacePaint(t *testing.T) {
	s := surface(t)
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	sys := DesignSystem{Styles: map[DesignPart]StylePatch{PartMatch: {Add: Italic}}}
	inside, err := s.WorkspacePanel(Rect{2, 1, 32, 6}, "Files", sys)
	check(t, err)
	if inside != (Rect{3, 2, 30, 4}) {
		t.Fatal(inside)
	}
	zero := 0
	check(t, s.WorkspaceHeading(inside, WorkspaceHeading{Title: "東京", Context: "src/", Meta: "1/2", Inset: &zero}, sys))
	row := WorkspaceRow{Label: strings.Clone("a海.txt"), Meta: "1 B", State: StateSelected | StateFocused}
	start, end, ok, err := Find(row.Label, "海")
	check(t, err)
	if !ok {
		t.Fatal("missing match")
	}
	row.MatchStart, row.MatchEnd = start, end
	area := Rect{3, 3, 30, 2}
	want, err := sys.MeasureRow(area, row)
	check(t, err)
	got, err := s.WorkspaceRow(area, row, sys)
	check(t, err)
	if got != want || got.Label != (Rect{4, 3, 23, 1}) || got.Meta != (Rect{29, 3, 3, 1}) || got.LabelCells != 7 || got.Clipped {
		t.Fatal(got, want)
	}
	hit, ok, err := s.CellAt(5, 3)
	check(t, err)
	style, err := sys.Style(PartMatch, row.State)
	check(t, err)
	if !ok || hit.Text() != "海" || hit.Style != style || style.Attrs&Italic == 0 {
		t.Fatal(hit, style)
	}
	snap, err := s.Snapshot()
	check(t, err)
	if !strings.Contains(snap, "src/東京") || !strings.Contains(snap, "1/2") || !strings.Contains(snap, "a海.txt") || !strings.HasPrefix(snap, strings.Repeat("#", 40)) {
		t.Fatal(snap)
	}
	area.Width = 10
	compact, err := sys.MeasureRow(area, row)
	check(t, err)
	if compact.Meta.Width != 0 || compact.Clipped {
		t.Fatal(compact)
	}
	row.Minimum = &zero
	compact, err = sys.MeasureRow(area, row)
	check(t, err)
	if compact.Meta.Width != 3 || !compact.Clipped {
		t.Fatal(compact)
	}
	area = Rect{30, 7, 40, 5}
	clipped, err := s.WorkspaceRow(area, row, sys)
	check(t, err)
	if clipped.Label.X != 31 || clipped.Label.Width != compact.Label.Width || clipped.Label.Y != 7 {
		t.Fatal(clipped)
	}
}

func TestWorkspaceRejectsInvalidInputsBeforePainting(t *testing.T) {
	s := surface(t)
	area := s.Area()
	sys := DesignSystem{}
	badColor := Color(0xffffffff)
	tooBig := MaxAxis + 1
	for _, invalid := range []DesignSystem{
		{Density: 3}, {InsetCells: &tooBig}, {Theme: &Theme{BG: badColor}},
		{Styles: map[DesignPart]StylePatch{PartFooter + 1: {}}},
		{Styles: map[DesignPart]StylePatch{PartTitle: {FG: &badColor}}},
		{Styles: map[DesignPart]StylePatch{PartTitle: {Opacity: 256}}},
		{Styles: map[DesignPart]StylePatch{PartTitle: {Add: 64}}},
	} {
		if _, err := invalid.Style(PartBody, 0); err != ErrRange {
			t.Fatal(invalid, err)
		}
	}
	if _, err := sys.Style(PartBody, 32); err != ErrRange {
		t.Fatal(err)
	}
	if _, _, err := sys.Spacing(tooBig); err != ErrRange {
		t.Fatal(err)
	}
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	before, err := s.Snapshot()
	check(t, err)
	long := strings.Repeat("a", MaxText)
	for _, row := range []WorkspaceRow{
		{Label: "\xff"}, {Meta: "bad\nline"}, {Label: long, Meta: "b"}, {State: 32}, {Minimum: &tooBig},
		{Label: "abc", MatchStart: 1, MatchEnd: 1}, {Label: "abc", MatchEnd: 4}, {Label: "abc", MatchStart: -1},
		{Label: "海", MatchStart: 1, MatchEnd: 3}, {Label: "海", MatchEnd: 2},
	} {
		if _, err := sys.MeasureRow(area, row); err != ErrRange {
			t.Fatal(err)
		}
		if _, err := s.WorkspaceRow(area, row, sys); err != ErrRange {
			t.Fatal(err)
		}
	}
	if _, err := s.WorkspacePanel(area, "bad\rtitle", sys); err != ErrRange {
		t.Fatal(err)
	}
	for _, h := range []WorkspaceHeading{{Context: "bad\n"}, {Inset: &tooBig}, {Title: "a", Context: long}} {
		if err := s.WorkspaceHeading(area, h, sys); err != ErrRange {
			t.Fatal(err)
		}
	}
	after, err := s.Snapshot()
	check(t, err)
	if after != before {
		t.Fatalf("invalid input changed surface: %q", after)
	}
	check(t, s.Close())
	if _, err = s.WorkspaceRow(area, WorkspaceRow{}, sys); err != ErrClosed {
		t.Fatal(err)
	}
	if _, err = s.WorkspacePanel(area, "", sys); err != ErrClosed {
		t.Fatal(err)
	}
	if err = s.WorkspaceHeading(area, WorkspaceHeading{}, sys); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestWorkspaceCompactMatchFocus(t *testing.T) {
	s := surface(t)
	sys := DesignSystem{Density: DensityCompact}
	row := WorkspaceRow{Label: "東京", State: StateSelected, MatchEnd: len("東京")}
	area := Rect{0, 0, 4, 1}
	before, err := s.WorkspaceRow(area, row, sys)
	check(t, err)
	idle, ok, err := s.CellAt(0, 0)
	check(t, err)
	if !ok || idle.Style.Attrs != Bold|Reverse {
		t.Fatal(idle)
	}
	row.State |= StateFocused
	after, err := s.WorkspaceRow(area, row, sys)
	check(t, err)
	focused, ok, err := s.CellAt(0, 0)
	check(t, err)
	if !ok || before != after || focused.Style.Attrs != Bold|Reverse|Underline {
		t.Fatal(before, after, focused)
	}
}

func TestWorkspaceStatus(t *testing.T) {
	s := surface(t)
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	body := PartBody
	gap := 1
	sys := DesignSystem{GapCells: &gap, Styles: map[DesignPart]StylePatch{
		PartSecondary: {Add: Italic},
		PartBody:      {Add: Bold},
	}}
	facts := []StatusFact{
		{Text: "東京", Short: "東", Priority: 255},
		{Text: "Read only", Short: "RO", Trailing: true, Priority: 8, Part: &body},
		{Text: "notes.txt"},
	}
	for _, tc := range []struct {
		width int
		want  []StatusSlot
	}{
		{1, []StatusSlot{{}, {}, {}}},
		{2, []StatusSlot{{Rect{3, 2, 2, 1}, StatusShort}, {}, {}}},
		{5, []StatusSlot{{Rect{3, 2, 2, 1}, StatusShort}, {Rect{6, 2, 2, 1}, StatusShort}, {}}},
		{30, []StatusSlot{{Rect{3, 2, 4, 1}, StatusFull}, {Rect{24, 2, 9, 1}, StatusFull}, {Rect{8, 2, 9, 1}, StatusFull}}},
	} {
		area := Rect{3, 2, tc.width, 2}
		measured, err := sys.MeasureStatus(area, facts)
		check(t, err)
		drawn, err := s.WorkspaceStatus(area, facts, sys)
		check(t, err)
		if !reflect.DeepEqual(measured, tc.want) || !reflect.DeepEqual(drawn, measured) {
			t.Fatalf("width %d: measured %v, drawn %v, want %v", tc.width, measured, drawn, tc.want)
		}
	}
	for x, part := range map[int]DesignPart{3: PartSecondary, 24: PartBody} {
		cell, ok, err := s.CellAt(x, 2)
		check(t, err)
		want, err := sys.Style(part, 0)
		check(t, err)
		if !ok || cell.Style != want {
			t.Fatal(cell, want)
		}
	}
	snap, err := s.Snapshot()
	check(t, err)
	if !strings.Contains(snap, "###東京 notes.txt       Read only#######\n"+strings.Repeat("#", 40)) {
		t.Fatalf("unexpected status line: %q", snap)
	}
	clipped, err := s.WorkspaceStatus(Rect{35, 7, 25, 2}, facts, sys)
	check(t, err)
	if clipped[0].Bounds != (Rect{35, 7, 2, 1}) || clipped[1].Bounds != (Rect{38, 7, 2, 1}) || clipped[2] != (StatusSlot{}) {
		t.Fatal(clipped)
	}
}

func TestWorkspaceStatusReservations(t *testing.T) {
	gap := 1
	sys := DesignSystem{GapCells: &gap}
	facts := []StatusFact{{Text: "9", ReserveCells: 3}, {Text: "ok"}}
	for width, x := range map[int]int{4: 2, 6: 4} {
		slots, err := sys.MeasureStatus(Rect{Width: width, Height: 1}, facts)
		check(t, err)
		if slots[0].Bounds.Width != 1 || slots[1].Bounds.X != x {
			t.Fatal(width, slots)
		}
	}
	facts = make([]StatusFact, 64)
	for i := range facts {
		facts[i] = StatusFact{Text: "a"}
	}
	facts[63].Priority = 1
	slots, err := sys.MeasureStatus(Rect{Width: 1, Height: 1}, facts)
	check(t, err)
	if len(slots) != 64 || slots[63].Form != StatusFull || slots[0].Form != StatusHidden {
		t.Fatal(slots)
	}
}

func TestWorkspaceStatusValidation(t *testing.T) {
	s := surface(t)
	area, sys := s.Area(), DesignSystem{}
	slots, err := s.WorkspaceStatus(area, nil, sys)
	check(t, err)
	if len(slots) != 0 {
		t.Fatal(slots)
	}
	check(t, s.Fill(0, 0, 40, 8, '#', Style{}))
	before, err := s.Snapshot()
	check(t, err)
	badPart := PartFooter + 1
	for i, bad := range []StatusFact{
		{}, {Text: " "}, {Text: "\xff"}, {Text: "a", Short: "b\n"}, {Text: "a\u2028b"},
		{Text: "x", Priority: -1}, {Text: "x", Priority: 256}, {Text: "x", Part: &badPart},
		{Text: "x", ReserveCells: -1}, {Text: "x", ReserveCells: MaxAxis + 1},
		{Text: "x", Short: strings.Repeat("a", MaxText-1)},
	} {
		facts := []StatusFact{{Text: "ok"}, bad}
		if _, err := sys.MeasureStatus(area, facts); err != ErrRange {
			t.Fatal(i, err)
		}
		if _, err := s.WorkspaceStatus(area, facts, sys); err != ErrRange {
			t.Fatal(i, err)
		}
	}
	many := make([]StatusFact, 65)
	for i := range many {
		many[i].Text = "ok"
	}
	if _, err := sys.MeasureStatus(area, many); err != ErrRange {
		t.Fatal(err)
	}
	after, err := s.Snapshot()
	check(t, err)
	if before != after {
		t.Fatal("invalid input changed surface")
	}
	check(t, s.Close())
	if _, err := s.WorkspaceStatus(area, nil, sys); err != ErrClosed {
		t.Fatal(err)
	}
}
