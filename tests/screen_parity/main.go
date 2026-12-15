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

type picker struct {
	json, confirmed bool
}

func (*picker) FocusedInput() bool { return true }

func (p *picker) Event(e ui.Event) ui.Action {
	switch {
	case e.Kind == ui.Key && e.Code == ui.Right:
		p.json = true
	case e.Kind == ui.Mouse && e.Action == ui.Press && e.Button == ui.MouseLeft && e.X == 1 && e.Y == 0:
		p.json = false
	case e.Kind == ui.Key && e.Code == ui.Enter:
		p.confirmed = true
	default:
		return ui.Ignore
	}
	return ui.Redraw
}

func (p *picker) Draw(s *ui.Surface) error {
	title, file := "*CSV    JSON", "東京.csv"
	if p.json {
		title, file = " CSV   *JSON", "東京.json"
	}
	if p.confirmed {
		file = "Use " + file
	}
	if err := s.Clear(0); err != nil {
		return err
	}
	if _, err := s.Text(0, 0, title, ui.Style{}); err != nil {
		return err
	}
	_, err := s.Text(0, 1, file, ui.Style{})
	return err
}

func run(rows int) {
	app := &picker{}
	screen, err := ui.NewTestScreen(app, 16, 4, ui.Options{
		Mouse:    rows == 0,
		Terminal: ui.TerminalOptions{InlineRows: rows},
	})
	check(err)
	defer screen.Close()
	snapshot := func() {
		_, _, err := screen.Step(0)
		check(err)
		text, err := screen.Snapshot()
		check(err)
		_, err = fmt.Print(text, "\x00")
		check(err)
	}
	feed := func(data string) { check(screen.Feed([]byte(data))) }
	snapshot()
	feed("\x1b[")
	feed("C")
	feed("\x1b[O\r\x1b[I")
	feed("\x1b[200~\r\x1b[201~")
	snapshot()
	feed("\x1b[<0;2;1")
	check(screen.Resize(14, 3))
	snapshot()
	feed("M\r\n")
	feed("\x1b[<0;2;1m\r\n")
	snapshot()
	feed("\x1b[<0;2;1M\x1b[<0;2;1m")
	snapshot()
	feed("\r")
	snapshot()
	feed("\x03\x1b[C")
	_, _, err = screen.Step(0)
	check(err)
	if !screen.Finished() || !app.confirmed {
		panic("expected a confirmed selection and a finished screen")
	}
	choice := "CSV"
	if app.json {
		choice = "JSON"
	}
	_, err = fmt.Print(choice, "\x00")
	check(err)
}

func main() {
	run(0)
	run(2)
}
