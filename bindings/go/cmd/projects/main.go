// Command projects filters a list, previews its selection, and prints it on Enter.
package main

import (
	"fmt"
	"log"
	"os"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

var labels = []string{"Build pipeline", "日本語ガイド", "Release notes", "Keyboard navigation"}
var details = []string{
	"Run the test suite before packaging.",
	"Check the installation steps in Japanese.",
	"Summarize changes for the next release.",
	"Test focus order on the settings screen.",
}

type projects struct {
	picker *ui.Picker
	choice string
	err    error
}

func (p *projects) Event(e ui.Event) ui.Action {
	result, err := p.picker.Handle(e)
	if err != nil {
		p.err = err
		return ui.Quit
	}
	switch result.Kind {
	case ui.PickChosen:
		p.choice = labels[result.Index]
		return ui.Quit
	case ui.PickCancelled:
		return ui.Quit
	case ui.PickChanged, ui.PickRejected:
		return ui.Redraw
	default:
		return ui.Ignore
	}
}

func (p *projects) Draw(s *ui.Surface) error {
	theme := ui.DefaultTheme()
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	area := s.Area()
	bands, err := s.Rows(area, 0, ui.Flex(1), ui.Fixed(1))
	if err != nil {
		return err
	}
	split := s.Columns
	if area.Width < 60 {
		split = s.Rows
	}
	panes, err := split(bands[0], 1, ui.Flex(2), ui.Flex(3))
	if err != nil {
		return err
	}
	left, err := s.TitledPanel(panes[0], "Projects", theme)
	if err != nil {
		return err
	}
	right, err := s.TitledPanel(panes[1], "Details", theme)
	if err != nil {
		return err
	}
	if err := p.picker.Draw(s, left, true, theme); err != nil {
		return err
	}
	i, selected, err := p.picker.Selected()
	if err != nil {
		return err
	}
	if selected {
		_, err = s.Markdown(right, "# "+labels[i]+"\n\n"+details[i], 0, theme)
	} else {
		err = s.Label(right, "No selection", ui.AlignCenter, theme)
	}
	if err != nil {
		return err
	}
	return s.Label(bands[1], "Type to filter   ↑↓ Select   Enter Print   Esc Quit", ui.AlignCenter, theme)
}

func run(snapshot bool) error {
	picker, err := ui.NewPicker(labels)
	if err != nil {
		return err
	}
	defer picker.Close()
	app := &projects{picker: picker}
	if snapshot {
		s, err := ui.New(80, 12)
		if err != nil {
			return err
		}
		defer s.Close()
		if err := app.Draw(s); err != nil {
			return err
		}
		text, err := s.Snapshot()
		if err != nil {
			return err
		}
		_, err = fmt.Print(text)
		return err
	}
	if err := ui.Run(app, ui.Options{Mouse: true}); err != nil {
		return err
	}
	if app.err != nil {
		return app.err
	}
	if app.choice != "" {
		_, err = fmt.Println(app.choice)
	}
	return err
}

func main() {
	snapshot := len(os.Args) == 2 && os.Args[1] == "--snapshot"
	if len(os.Args) > 1 && !snapshot {
		log.Fatal("usage: projects [--snapshot]")
	}
	if err := run(snapshot); err != nil {
		log.Fatal(err)
	}
}
