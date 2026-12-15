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
	theme, err := ui.ThemePreset(ui.PresetHarbor)
	if err != nil {
		return err
	}
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	area := s.Area()
	frame, live := s.FrameInfo()
	focused := !live || frame.Focused
	if area.Height == 1 {
		state, err := c.editor.SubmissionState()
		if err != nil {
			return err
		}
		if state != ui.SubmitRejected {
			return c.editor.Draw(s, area, focused, theme)
		}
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
	state, err := c.editor.SubmissionState()
	if err != nil {
		return err
	}
	return drawFooter(s, rows[1], state, theme)
}

func drawFooter(s *ui.Surface, row ui.Rect, state ui.SubmissionState, theme ui.Theme) error {
	w := row.Width
	style := theme.HintStyle()
	switch state {
	case ui.SubmitReady:
		style.Alignment = ui.AlignCenter
		if w >= 43 {
			style.Gap = 3
		}
		bare := ""
		items := []ui.Hint{
			{Key: "Ctrl+S", Priority: 2},
			{Key: "Enter", Label: "Newline"},
			{Key: "Esc", Label: "Cancel", Compact: &bare, Priority: 1},
		}
		if w >= 6 && w < 10 {
			items[0].Key = "^S"
		}
		if w >= 17 {
			items[0].Label = "Submit"
		}
		if w >= 39 {
			items[1].Label = "New line"
		}
		_, err := s.Hints(row, items, style)
		return err
	case ui.SubmitPendingPaste:
		text := "Pasting…"
		if w < 8 {
			text = "…"
		}
		return s.LabelStyle(row, text, ui.AlignLeft, *style.Label)
	case ui.SubmitRejected:
		system := ui.DesignSystem{Theme: &theme}
		warning, err := system.Style(ui.PartWarning, 0)
		if err != nil {
			return err
		}
		if _, err := s.Text(row.X, row.Y, "!", warning); err != nil || w <= 2 {
			return err
		}
		reason := ""
		switch {
		case w >= 38:
			reason = "Input rejected  Edit or "
		case w >= 32:
			reason = "Rejected  Edit or "
		case w >= 19:
			reason = "Rejected  "
		}
		n, err := s.Text(row.X+2, row.Y, reason, ui.Style{FG: theme.FG, BG: theme.BG})
		if err != nil {
			return err
		}
		keys := []ui.Hint{{Key: "F2"}, {Key: "Esc"}}
		if w >= 51 {
			keys[0].Label, keys[1].Label = "Keep draft", "Cancel"
		} else if w >= 9 {
			keys[0].Label = "Keep"
		}
		if w < 24 {
			keys = keys[:1]
		}
		style.Gap = w // Align Esc with the right edge.
		row.X += 2 + n
		row.Width -= 2 + n
		_, err = s.Hints(row, keys, style)
		return err
	}
	return ui.ErrABI
}

const usage = `usage: compose [--snapshot [WIDTH HEIGHT]] [--wrap=word|glyph|prose]
Enter inserts a line. Ctrl+S prints the exact draft. Esc cancels.
After rejected input, edit or press F2 to keep the draft (64 KiB max).
Long lines scroll horizontally by default. Wrapping adds no newlines.
  --wrap=word   Prefer breaks after spaces and tabs.
  --wrap=glyph  Break at grapheme boundaries.
  --wrap=prose  Prefer word and East Asian punctuation breaks.
  --snapshot    Print a sample (default 60 x 12) without opening a terminal.`

func run(args []string) (string, error) {
	snapshot, rest, err := ui.ParseSnapshot(args, 60, 12)
	if err != nil {
		return "", errors.New(usage)
	}
	wrap := ui.WrapNone
	for _, arg := range rest {
		switch {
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
	if snapshot != nil {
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
	if snapshot != nil {
		screen, err := ui.NewTestScreen(app, snapshot.Width, snapshot.Height, options)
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
