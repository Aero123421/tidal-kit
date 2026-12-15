package main

import (
	"fmt"

	t "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func rect(r t.Rect) string {
	return fmt.Sprintf("%d,%d,%d,%d", r.X, r.Y, r.Width, r.Height)
}

func layout(r t.RowLayout, err error) {
	check(err)
	clipped := 0
	if r.Clipped {
		clipped = 1
	}
	fmt.Printf("%s,%s,%d,%d\x00", rect(r.Label), rect(r.Meta), r.LabelCells, clipped)
}

func page(g t.HintGuideLayout, err error) {
	check(err)
	for _, p := range []t.GuidePosition{g.First, g.Previous, g.Next, g.PageUp, g.PageDown, g.Last} {
		fmt.Printf("%d,%d,", p.Item, p.Line)
	}
	fmt.Printf("%d,%d,%d,%d,%d\x00", g.End, g.Count, g.Rows, g.TotalRows, g.LabelX)
}

func main() {
	paper, err := t.ThemePreset(t.PresetPaper)
	check(err)
	ink, gap, zero := t.Color(0x123456), 4, 0
	system := t.DesignSystem{
		Theme: &paper, Density: t.DensitySpacious, GapCells: &gap,
		Styles: map[t.DesignPart]t.StylePatch{
			t.PartTitle: {FG: &ink, Opacity: 128, Add: t.Italic, Remove: t.Bold},
		},
	}
	for _, width := range []int{3, 96} {
		inset, space, err := system.Spacing(width)
		check(err)
		fmt.Printf("%d,%d\x00", inset, space)
	}
	for _, width := range []int{79, 80, 96} {
		panes, err := system.Split(t.Rect{X: 3, Y: 2, Width: width, Height: 8}, t.WorkspaceOptions{})
		check(err)
		detail := t.Rect{}
		if panes.HasDetail {
			detail = panes.Detail
		}
		fmt.Printf("%s,%s\x00", rect(panes.List), rect(detail))
	}
	ui, err := t.New(40, 6)
	check(err)
	defer ui.Close()
	inner, err := ui.WorkspacePanel(t.Rect{X: 1, Width: 38, Height: 6}, "Files", system)
	check(err)
	fmt.Printf("%s\x00", rect(inner))
	heading := t.WorkspaceHeading{Title: "Docs", Context: "src/", Meta: "1/2", Inset: &zero}
	check(ui.WorkspaceHeading(inner, heading, system))
	row := t.WorkspaceRow{
		Label: "notes-東京テ\u3099モ-file.txt", Meta: "4 B", MatchStart: 9, MatchEnd: 15,
		State: t.StateSelected | t.StateFocused,
	}
	for i, width := range []int{36, 13, 7} {
		area := t.Rect{X: 2, Y: i + 2, Width: width, Height: 1}
		layout(system.MeasureRow(area, row))
		layout(ui.WorkspaceRow(area, row, system))
	}
	for x := 21; x <= 22; x++ {
		state := t.StatePressed | t.StateFocused
		if x == 22 {
			state |= t.StateDisabled
		}
		style, err := system.Style(t.PartButton, state)
		check(err)
		_, err = ui.Text(x, 4, "B", style)
		check(err)
	}
	svg, err := ui.SnapshotSVG(t.SVGOptions{})
	check(err)
	fmt.Printf("%s\x00", svg)
	keys := []t.Hint{
		{Key: "Ctrl+S", Label: "Review the change"},
		{Key: "↑↓", Label: "次の区間を見る"},
		{Key: "Space", Label: "Resume the current job"},
		{Key: "?", Label: "Show controls"},
	}
	opts := t.HintGuideOptions{System: system, Disabled: []int{2}}
	page(t.MeasureHintGuide(8, 2, keys, opts))
	normal, err := t.MeasureHintGuide(24, 4, keys, opts)
	page(normal, err)
	opts.First = normal.Next
	page(ui.HintGuide(t.Rect{X: 2, Y: 1, Width: 24, Height: 4}, keys, opts))
	svg, err = ui.SnapshotSVG(t.SVGOptions{})
	check(err)
	fmt.Printf("%s\x00", svg)

	check(ui.Resize(84, 7))
	danger, title, warning := t.PartDanger, t.PartTitle, t.PartWarning
	facts := []t.StatusFact{
		{Text: "4 errors", Short: "E 4", Part: &danger, Priority: 5, ReserveCells: 12},
		{Text: "Cafe\u0301", Part: &title, Priority: 6, Trailing: true},
		{Text: "6 alerts", Short: "W 6", Part: &warning, Priority: 5},
		{Text: "位置 1/4", Short: "1/4", Priority: 10, Trailing: true, ReserveCells: 14},
		{Text: "7 skipped", Priority: 5},
	}
	for _, y := range []int{1, 6} {
		_, err := ui.WorkspaceStatus(t.Rect{X: 1, Y: y, Width: 3, Height: 1}, []t.StatusFact{{Text: "###"}}, system)
		check(err)
	}
	status := func(slots []t.StatusSlot, err error) {
		check(err)
		for i, slot := range slots {
			if i != 0 {
				fmt.Print(",")
			}
			fmt.Printf("%s,%d", rect(slot.Bounds), slot.Form)
		}
		fmt.Print("\x00")
	}
	for i, width := range []int{1, 20, 36, 45, 80} {
		area := t.Rect{X: 2, Y: i + 1, Width: width, Height: 2}
		status(system.MeasureStatus(area, facts))
		status(ui.WorkspaceStatus(area, facts, system))
	}
	svg, err = ui.SnapshotSVG(t.SVGOptions{})
	check(err)
	fmt.Printf("%s\x00", svg)
}
