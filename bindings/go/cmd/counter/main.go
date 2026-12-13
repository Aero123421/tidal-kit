package main

import (
	"fmt"
	"log"

	"github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type counter struct{ count uint64 }

func (c *counter) Event(e tidal.Event) tidal.Action {
	switch {
	case e.Kind == tidal.Key && e.Code == tidal.Escape:
		return tidal.Quit
	case e.Kind == tidal.Key && e.Code == tidal.Enter,
		e.Kind == tidal.Mouse && e.Action == tidal.Press && e.Button == tidal.MouseLeft:
		c.count++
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
	if _, err := ui.Text(0, 0, fmt.Sprintf("カウント   %d", c.count), style); err != nil {
		return err
	}
	if _, h := ui.Size(); h > 1 {
		style.FG = 0xf2f1fc
		_, err := ui.Text(0, 1, "Enter / click  +1       Esc  quit", style)
		return err
	}
	return nil
}

func main() {
	if err := tidal.RunCLI(&counter{}, tidal.Options{Mouse: true}); err != nil {
		log.Fatal(err)
	}
}
