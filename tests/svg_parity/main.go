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

func svg(s string, err error) {
	check(err)
	_, err = fmt.Fprint(os.Stdout, s, "\x00")
	check(err)
}

func ansi(data []byte, err error) {
	check(err)
	_, err = os.Stdout.Write(append(data, 0))
	check(err)
}

func main() {
	ui, err := t.New(10, 2)
	check(err)
	defer ui.Close()
	style := t.Style{FG: 0x69e1e5, BG: 0x111827, Attrs: t.Bold | t.Italic | t.Underline}
	_, err = ui.Text(1, 0, "<&>e\u0301海👩‍💻", style)
	check(err)
	_, err = ui.Render()
	check(err)
	style.Attrs = 0
	_, err = ui.Text(1, 1, "██▌⢁", style)
	check(err)
	opts := t.SVGOptions{VectorDots: true}
	svg(ui.SnapshotSVG(t.SVGOptions{}))
	svg(ui.SnapshotSVG(opts))
	ansi(ui.Render())
	check(ui.SetMode(t.Indexed))
	svg(ui.SnapshotSVG(opts))
	check(ui.SetMode(t.Mono))
	svg(ui.SnapshotSVG(opts))
	ansi(ui.Render())
}
