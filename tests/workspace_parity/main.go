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
}
