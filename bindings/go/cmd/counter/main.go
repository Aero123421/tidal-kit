package main

import (
	"errors"
	"fmt"
	"math"
	"os"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type counter struct{ count uint64 }

func (c *counter) Event(e tidal.Event) tidal.Action {
	switch {
	case e.Kind == tidal.Key && e.Code == tidal.Escape:
		return tidal.Quit
	case e.Kind == tidal.Key && e.Code == tidal.Enter,
		e.Kind == tidal.Mouse && e.Action == tidal.Press && e.Button == tidal.MouseLeft:
		if c.count < math.MaxUint64 {
			c.count++
		}
		return tidal.Redraw
	default:
		return tidal.Ignore
	}
}

func (c *counter) Draw(ui *tidal.Surface) error {
	style := tidal.Style{FG: 0x69e1e5, BG: 0x0b0e18}
	if err := ui.Clear(style.BG); err != nil {
		return err
	}
	width, height := ui.Size()
	label := fmt.Sprintf("カウント   %d", c.count)
	if columns, err := tidal.Width(label); err != nil {
		return err
	} else if columns > width {
		label = fmt.Sprint(c.count)
		if len(label) > width {
			label = "…"
		}
	}
	if _, err := ui.Text(0, 0, label, style); err != nil {
		return err
	}
	if height > 1 {
		style.FG = 0xf2f1fc
		for _, hint := range []string{"Enter / click  +1       Esc  quit", "Enter +1 Esc", "Enter Esc", "Esc"} {
			columns, err := tidal.Width(hint)
			if err != nil {
				return err
			}
			if columns <= width {
				_, err = ui.Text(0, 1, hint, style)
				return err
			}
		}
	}
	return nil
}

func run(args []string) error {
	const usage = "usage: counter [--snapshot [WIDTH HEIGHT]]"
	if len(args) == 1 && (args[0] == "--help" || args[0] == "-h") {
		_, err := fmt.Println(usage + "\nPress Enter or click to count. Esc quits.\n" +
			"--snapshot  Print a plain preview without opening a terminal.")
		return err
	}
	snapshot, rest, err := tidal.ParseSnapshot(args, 33, 2)
	if err != nil || len(rest) != 0 {
		return errors.New(usage)
	}
	app := &counter{}
	options := tidal.Options{Mouse: true}
	if snapshot == nil {
		return tidal.RunCLI(app, options)
	}
	screen, err := tidal.NewTestScreen(app, snapshot.Width, snapshot.Height, options)
	if err != nil {
		return err
	}
	defer screen.Close()
	if _, _, err := screen.Step(0); err != nil {
		return err
	}
	frame, err := screen.Snapshot()
	if err != nil {
		return err
	}
	_, err = fmt.Println(frame)
	return err
}

func main() {
	if err := run(os.Args[1:]); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
