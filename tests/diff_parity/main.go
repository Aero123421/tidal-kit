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
	for _, x := range []int{10, 65, -1} {
		var hit bool
		if x < 0 {
			hit = must(view.Find("LAST", false))
		} else {
			hit = must(view.SelectAt(x, 3))
		}
		check(view.DrawDusk(screen, area))
		info := must(view.Info())
		row, ok, err := view.Row(info.Selected)
		check(err)
		if !hit || !ok || !info.HasSelection {
			panic("missing selection")
		}
		kind := map[ui.DiffRowKind]string{ui.DiffRemoved: "removed", ui.DiffAdded: "added"}[row.Kind]
		fmt.Printf("%d|%d|%s|%d|%d|%s|%s\x00%s\x00%s\x00", row.Index, row.Hunk, kind,
			row.OldLine, row.NewLine, row.Path, row.Text, must(screen.Snapshot()), must(screen.Render()))
	}
}
