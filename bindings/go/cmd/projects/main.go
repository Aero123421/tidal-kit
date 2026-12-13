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

// Sample additions and deletions, Monday through Sunday.
var week = [][7][2]uint32{
	{{7, 0}, {18, 6}, {4, 2}, {28, 13}, {13, 0}, {0, 0}, {3, 1}},
	{{15, 3}, {6, 0}, {24, 7}, {11, 1}, {0, 0}, {4, 2}, {18, 0}},
	{{0, 0}, {3, 1}, {6, 0}, {14, 6}, {23, 8}, {9, 0}, {1, 1}},
	{{13, 6}, {32, 18}, {0, 0}, {6, 0}, {20, 2}, {9, 0}, {0, 0}},
}

func activity(s *ui.Surface, area ui.Rect, used, i int) error {
	if area.Width < 28 || area.Height < used+5 {
		return nil
	}
	theme := ui.DuskTheme()
	var bars [7]ui.Bar
	var added, removed uint32
	for n, pair := range week[i] {
		bars[n] = ui.Bar{Up: pair[0], Down: pair[1]}
		added += pair[0]
		removed += pair[1]
	}
	if area.Height > used+5 {
		used++
	}
	rows, err := s.Rows(area, 0, ui.Fixed(used), ui.Fixed(1), ui.Flex(1), ui.Fixed(1))
	if err != nil {
		return err
	}
	title := rows[1]
	file := []string{"build.yml", "guide.md", "notes.md", "focus.rs"}[i]
	// Leave 18 cells for the longest caption even in the narrowest chart.
	spacing := 2
	if title.Width < 30 {
		spacing = 1
	}
	columns, err := s.Columns(title, spacing, ui.Flex(1), ui.Fixed(4), ui.Fixed(4))
	if err != nil {
		return err
	}
	if err = s.Label(columns[0], file+" · 7 days", ui.AlignLeft, theme); err != nil {
		return err
	}
	theme.FG = 0x72e5bc
	if err = s.Label(columns[1], fmt.Sprintf("+%d", added), ui.AlignLeft, theme); err != nil {
		return err
	}
	theme.FG = 0xff9195
	if err = s.Label(columns[2], fmt.Sprintf("−%d", removed), ui.AlignLeft, theme); err != nil {
		return err
	}
	plot, err := s.DivergingBars(rows[2], bars[:], ui.BarOptions{})
	if err != nil {
		return err
	}
	theme.FG = theme.Muted
	for n, day := range []string{"Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"} {
		if band, ok := plot.Band(n); ok {
			label := ui.Rect{X: band.X, Y: rows[3].Y, Width: band.Width - 1, Height: 1}
			if err := s.Label(label, day, ui.AlignCenter, theme); err != nil {
				return err
			}
		}
	}
	return nil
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
	theme := ui.DuskTheme()
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	area := s.Area()
	if area.Width < 24 || area.Height < 10 {
		return p.picker.Draw(s, area, true, theme)
	}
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
		if right.Width >= 43 {
			right.X++
			right.Width -= 2
		}
		used, drawErr := s.Markdown(right, "# "+labels[i]+"\n\n"+details[i], 0, theme)
		if drawErr != nil {
			return drawErr
		}
		err = activity(s, right, used, i)
	} else {
		err = s.Label(right, "No selection", ui.AlignCenter, theme)
	}
	if err != nil {
		return err
	}
	keys := "Type to filter   ↑↓ Select   Enter Print   Esc Quit"
	if area.Width < 34 {
		keys = "Enter Print  Esc Quit"
	} else if area.Width < 51 {
		keys = "↑↓ Select   Enter Print   Esc Quit"
	}
	return s.Label(bands[1], keys, ui.AlignCenter, theme)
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
		// A text snapshot has no background color for partial downward bars.
		if err := s.SetMode(ui.Mono); err != nil {
			return err
		}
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
