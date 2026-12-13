// Command compose edits a message on the controlling terminal and prints it on Ctrl+S.
package main

import (
	"fmt"
	"log"
	"os"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type compose struct {
	editor   *ui.TextArea
	submit   bool
	rejected bool
	err      error
}

func (c *compose) Event(e ui.Event) ui.Action {
	if e.Kind == ui.Key {
		switch {
		case e.Code == ui.Escape:
			return ui.Quit
		case e.Code == ui.F2 && e.Mods == 0 && c.rejected:
			c.rejected = false
			return ui.Redraw
		case e.Code == ui.Char && e.Mods == ui.Ctrl && e.Rune == 's':
			if c.rejected {
				return ui.Redraw
			}
			c.submit = true
			return ui.Quit
		}
	}
	result, err := c.editor.Handle(e)
	if err != nil {
		c.err = err
		return ui.Quit
	}
	switch result {
	case ui.EditIgnored:
		return ui.Ignore
	case ui.EditRejected:
		c.rejected = true
	case ui.EditEdited:
		c.rejected = false
	}
	return ui.Redraw
}

func (c *compose) Draw(s *ui.Surface) error {
	theme := ui.DefaultTheme()
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	area := s.Area()
	if area.Height == 1 && !c.rejected {
		return c.editor.Draw(s, area, true, theme)
	}
	rows, err := s.Rows(area, 0, ui.Flex(1), ui.Fixed(1))
	if err != nil {
		return err
	}
	inside := rows[0]
	if inside.Height >= 3 && inside.Width >= 5 {
		inside, err = s.TitledPanel(inside, "Compose", theme)
		if err != nil {
			return err
		}
	}
	if err := c.editor.Draw(s, inside, true, theme); err != nil {
		return err
	}
	return s.Label(rows[1], footerHint(rows[1].Width, c.rejected), ui.AlignCenter, theme)
}

func footerHint(width int, rejected bool) string {
	// These labels are ASCII, so each byte takes one cell.
	hints := []string{
		"Ctrl+S Submit   Enter New line   Esc Cancel",
		"Ctrl+S Submit  Enter Newline  Esc",
		"Ctrl+S Submit  Esc Cancel",
		"Ctrl+S Esc",
		"^S Esc",
	}
	fallback := "Esc"
	if rejected {
		hints = []string{
			"Input rejected   UTF-8, 64 KiB max   Edit or F2 Keep",
			"Input rejected  64 KiB max  F2 Keep",
			"Input rejected  F2 Keep",
			"Input rejected  F2",
			"Rejected F2",
			"Err F2",
		}
		fallback = "Err"
	}
	for _, hint := range hints {
		if len(hint) <= width {
			return hint
		}
	}
	return fallback
}

func run(snapshot bool) (string, error) {
	initial := ""
	if snapshot {
		initial = "Release notes\n日本語のガイド"
	}
	editor, err := ui.NewTextArea(initial, 64<<10)
	if err != nil {
		return "", err
	}
	defer editor.Close()
	app := &compose{editor: editor}
	options := ui.Options{Mouse: true, Terminal: ui.TerminalOptions{ControllingTTY: true}}
	if snapshot {
		screen, err := ui.NewTestScreen(app, 60, 12, options)
		if err != nil {
			return "", err
		}
		defer screen.Close()
		if _, _, err := screen.Step(0); err != nil {
			return "", err
		}
		return screen.Snapshot()
	}
	if err := ui.RunCLI(app, options); err != nil {
		return "", err
	}
	if !app.submit {
		return "", app.err
	}
	return editor.Text()
}

func main() {
	snapshot := len(os.Args) == 2 && os.Args[1] == "--snapshot"
	if len(os.Args) > 1 && !snapshot {
		log.Fatal("usage: compose [--snapshot]")
	}
	text, err := run(snapshot)
	if err != nil {
		log.Fatal(err)
	}
	if _, err := fmt.Print(text); err != nil {
		log.Fatal(err)
	}
}
