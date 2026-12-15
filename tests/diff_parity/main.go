package main

import (
	"fmt"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func must[T any](value T, err error) T {
	check(err)
	return value
}

func main() {
	screen := must(ui.New(85, 6))
	defer screen.Close()
	area := ui.Rect{X: 3, Y: 1, Width: 82, Height: 5}
	view := must(ui.NewDiffView("--- a/x\n+++ b/海.zig\n@@ -42 +51,2 @@\n-old\n+新しい\n+more\n--- a/other\n+++ /dev/null\n@@ -90 +0,0 @@\n-last\n"))
	defer view.Close()
	check(view.SetSplit(true))
	check(view.DrawDusk(screen, area))
	if !must(view.Find("LAST", false)) || must(view.SelectAt(43, 3)) || must(view.SelectAt(10, 4)) {
		panic("unexpected selection")
	}
	for step := 0; step < 5; step++ {
		var hit bool
		switch step {
		case 0:
			hit = must(view.SelectAt(10, 3))
		case 1:
			hit = must(view.SelectAt(65, 3))
		case 2, 3:
			hit = must(view.Handle(ui.Event{Kind: ui.Key, Code: ui.Char, Rune: 't'}))
		default:
			hit = must(view.Find("LAST", false))
		}
		check(view.DrawDusk(screen, area))
		info := must(view.Info())
		row, ok, err := view.Row(info.Selected)
		check(err)
		if !hit || !ok || !info.HasSelection {
			panic("missing selection")
		}
		other, paired, err := view.PairedIndex()
		check(err)
		if paired != (step < 4) || paired && other != 3-row.Index {
			panic("unexpected pair")
		}
		kind := map[ui.DiffRowKind]string{ui.DiffRemoved: "removed", ui.DiffAdded: "added"}[row.Kind]
		fmt.Printf("%d|%d|%s|%d|%d|%s|%s\x00%s\x00%s\x00", row.Index, row.Hunk, kind,
			row.OldLine, row.NewLine, row.Path, row.Text, must(screen.Snapshot()), must(screen.Render()))
	}
}
