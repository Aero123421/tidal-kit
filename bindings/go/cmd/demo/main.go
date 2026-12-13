//go:build cgo && (linux || darwin || (windows && amd64))

// Demonstrate one ANSI frame. The host owns terminal setup and teardown.
package main

import (
	"fmt"
	"os"

	tidal "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func draw() error {
	ui, err := tidal.New(48, 9)
	if err != nil {
		return err
	}
	defer ui.Close()

	const bg = 0x0b101b
	const accent = 0x68e0df
	if err := ui.Panel(0, 0, 48, 9, 0x434c68, bg); err != nil {
		return err
	}
	if _, err := ui.Text(3, 1, "Tidal Kit   /   Go", tidal.Style{FG: accent, BG: bg, Attrs: tidal.Bold}); err != nil {
		return err
	}
	if err := ui.Batch([]tidal.Command{
		{Op: tidal.OpText, X: 3, Y: 3, Text: "描画中   72%", Style: tidal.Style{FG: 0xe5edff, BG: bg}},
		{Op: tidal.OpProgress, X: 3, Y: 4, Width: 42, Value: 0.72, Style: tidal.Style{FG: accent, BG: 0x252e40}},
		{Op: tidal.OpLine, X: 6, Y: 28, X1: 44, Y1: 23, Style: tidal.Style{FG: 0x977aff}},
		{Op: tidal.OpLine, X: 44, Y: 23, X1: 89, Y1: 29, Style: tidal.Style{FG: 0xc18afd}},
	}); err != nil {
		return err
	}
	if err := ui.Present(os.Stdout); err != nil {
		return err
	}
	_, err = fmt.Fprint(os.Stdout, "\r\n")
	return err
}

func main() {
	if err := draw(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
