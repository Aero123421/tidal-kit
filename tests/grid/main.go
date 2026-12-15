package main

import (
	"fmt"
	"os"

	t "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func check(err error) {
	if err != nil {
		panic(err)
	}
}

func main() {
	ui, err := t.New(24, 5)
	check(err)
	defer ui.Close()
	grid, err := t.NewDataGrid(0xffffffff, []int{3, 6, 5, 4}, 1)
	check(err)
	defer grid.Close()
	headers := []string{"ID", "Name", "Type", "N"}
	labels := []string{"7", "海e\u0301", "π", "42"}
	cell := func(row, col int) (string, error) {
		fmt.Printf("%d:%d ", row, col)
		return labels[col], nil
	}
	send := func(e t.Event) t.GridResult {
		result, err := grid.Handle(e)
		check(err)
		return result
	}
	enter := t.Event{Kind: t.Key, Code: t.Enter}
	for _, size := range [][2]int{{24, 5}, {11, 5}, {3, 2}} {
		check(ui.Resize(size[0], size[1]))
		opts := t.GridOptions{Theme: t.DuskTheme(), Focused: size[0] != 11,
			Alignments: []t.Alignment{t.AlignLeft, t.AlignLeft, t.AlignCenter, t.AlignRight}}
		check(grid.Draw(ui, t.Rect{2, 1, 80, 12}, headers, cell, opts))
		text, err := ui.Snapshot()
		check(err)
		cursor, ok, err := grid.CursorBounds()
		check(err)
		if !ok {
			panic("no visible cursor")
		}
		fmt.Printf("\x00%d,%d,%d,%d\x00%s\x00", cursor.X, cursor.Y, cursor.Width, cursor.Height, text)
		ansi, err := ui.Render()
		check(err)
		_, err = os.Stdout.Write(ansi)
		check(err)
		fmt.Print("\x00")
		if size[0] == 24 {
			sort := send(t.Event{Kind: t.Mouse, Button: t.MouseLeft, Action: t.Press, X: 19, Y: 1})
			if sort.Kind != t.GridSort || sort.Column != 3 || sort.Order != t.GridAscending {
				panic("sort")
			}
			check(grid.SetSort(sort.Column, sort.Order))
			send(t.Event{Kind: t.Mouse, Button: t.MouseLeft, Action: t.Press, X: 2, Y: 2})
			if send(enter).Kind != t.GridIgnored {
				panic("stale activation")
			}
			check(grid.Select(0, 0, false))
			send(t.Event{Kind: t.Key, Code: t.End, Mods: t.Ctrl | t.Shift})
		}
	}
	if hit := send(enter); hit.Kind != t.GridActivate || hit.Row != 0xfffffffe || hit.Column != 3 {
		panic(hit)
	}
}
