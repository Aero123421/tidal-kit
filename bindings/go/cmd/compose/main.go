// Command compose edits a message on the controlling terminal and prints it on Ctrl+S.
package main

import (
	"errors"
	"fmt"
	"os"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

type compose struct {
	editor *ui.TextArea
	output *string
	err    error
}

// Ignore stray edits and Ctrl+S while the terminal reports lost focus.
func (*compose) FocusedInput() bool { return true }

func (c *compose) Event(e ui.Event) ui.Action {
	if e.Kind == ui.Key {
		switch {
		case e.Code == ui.Escape:
			return ui.Quit
		case e.Code == ui.F2 && e.Mods == 0:
			if _, err := c.editor.AcknowledgeRejection(); err != nil {
				c.err = err
				return ui.Quit
			}
			return ui.Redraw
		case e.Code == ui.Char && e.Mods == ui.Ctrl && e.Rune == 's':
			text, ok, err := c.editor.Submission()
			if err != nil {
				c.err = err
				return ui.Quit
			}
			if !ok {
				return ui.Redraw
			}
			c.output = &text
			return ui.Quit
		}
	}
	result, err := c.editor.Handle(e)
	if err != nil {
		c.err = err
		return ui.Quit
	}
	if result == ui.EditIgnored {
		return ui.Ignore
	}
	return ui.Redraw
}

func (c *compose) Draw(s *ui.Surface) error {
	theme := ui.DefaultTheme()
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	area := s.Area()
	frame, live := s.FrameInfo()
	focused := !live || frame.Focused
	state, err := c.editor.SubmissionState()
	if err != nil {
		return err
	}
	rejected := state == ui.SubmitRejected
	if area.Height == 1 && !rejected {
		return c.editor.Draw(s, area, focused, theme)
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
	if err := c.editor.Draw(s, inside, focused, theme); err != nil {
		return err
	}
	return s.Label(rows[1], footerHint(rows[1].Width, rejected), ui.AlignCenter, theme)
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

const usage = `usage: compose [--snapshot] [--wrap=word|glyph|prose]
Enter inserts a line. Ctrl+S prints the exact draft. Esc cancels.
Long lines scroll horizontally by default. Wrapping adds no newlines.
  --wrap=word   Prefer breaks after spaces and tabs.
  --wrap=glyph  Break at grapheme boundaries.
  --wrap=prose  Prefer word and East Asian punctuation breaks.
  --snapshot    Print a 60 x 12 sample without opening a terminal.`

func run(args []string) (string, error) {
	snapshot, wrap := false, ui.WrapNone
	for _, arg := range args {
		switch {
		case arg == "--snapshot" && !snapshot:
			snapshot = true
		case arg == "--wrap=word" && wrap == ui.WrapNone:
			wrap = ui.WrapWord
		case arg == "--wrap=glyph" && wrap == ui.WrapNone:
			wrap = ui.WrapGlyph
		case arg == "--wrap=prose" && wrap == ui.WrapNone:
			wrap = ui.WrapProse
		case (arg == "--help" || arg == "-h") && len(args) == 1:
			return usage + "\n", nil
		default:
			return "", errors.New(usage)
		}
	}
	initial := ""
	if snapshot {
		initial = "Release notes\n日本語のガイド"
		if wrap != ui.WrapNone {
			initial += "\n\nThe editor now wraps long sentences as you resize the terminal. Saving keeps the original line breaks.\n\n" +
				"入力中の文章は画面の幅に合わせて折り返されます。保存した文章には改行が追加されません。"
		}
	}
	editor, err := ui.NewTextArea(initial, 64<<10)
	if err != nil {
		return "", err
	}
	defer editor.Close()
	if err := editor.SetWrap(wrap); err != nil {
		return "", err
	}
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
	if app.output == nil {
		return "", app.err
	}
	return *app.output, nil
}

func main() {
	text, err := run(os.Args[1:])
	if err == nil {
		_, err = fmt.Print(text)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
