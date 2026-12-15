// Command projects filters a list, previews its selection, and prints it on Enter.
package main

import (
	"fmt"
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

const (
	searchID ui.FocusID = iota + 1
	reviewID
	printID
	cancelID
)

type projects struct {
	picker            *ui.Picker
	focus             *ui.FocusRouter
	review, choice    string
	redrawModal       bool
	rejected, pasting bool
	err               error
}

func (*projects) FocusedInput() bool { return true }

func (p *projects) Event(e ui.Event) ui.Action {
	action, err := p.route(e)
	if err != nil {
		p.err = err
		return ui.Quit
	}
	return action
}

func (p *projects) setReview(label string) (ui.Action, error) {
	p.review, p.redrawModal = label, true
	return ui.Redraw, p.focus.Invalidate()
}

func (p *projects) route(e ui.Event) (ui.Action, error) {
	r, err := p.focus.Handle(e)
	if err != nil {
		return ui.Quit, err
	}
	// Wait for Draw before accepting global shortcuts such as Escape too.
	if p.redrawModal {
		return ui.Redraw, nil
	}
	// Confirm on release so the user can drag off a button to cancel.
	confirmed, err := p.focus.Confirmed()
	if err != nil {
		return ui.Quit, err
	}
	if p.pasting && (r.Focused != searchID || e.Kind == ui.Focus && !e.Focused) {
		// The router drops the rest of the paste. Discard the picker's prefix.
		if _, err := p.picker.Handle(ui.Event{Kind: ui.Focus}); err != nil {
			return ui.Quit, err
		}
		if _, err := p.picker.Handle(ui.Event{Kind: ui.PasteEnd}); err != nil {
			return ui.Quit, err
		}
		p.pasting, p.rejected = false, true
		return ui.Redraw, nil
	}
	if e.Kind == ui.Key && e.Code == ui.Escape {
		if p.review == "" {
			return ui.Quit, nil
		}
		return p.setReview("")
	}
	switch r.Target {
	case searchID, reviewID:
		if r.Target == reviewID {
			if confirmed != reviewID {
				break
			}
			// Ask the picker to validate the choice, including rejected pastes.
			e = ui.Event{Kind: ui.Key, Code: ui.Enter}
		}
		if e.Kind == ui.PasteBegin {
			p.pasting = true
		}
		if e.Kind == ui.PasteEnd {
			p.pasting = false
		}
		result, err := p.picker.Handle(e)
		if err != nil {
			return ui.Quit, err
		}
		switch result.Kind {
		case ui.PickChosen:
			if r.Target == reviewID {
				return p.setReview(labels[result.Index])
			}
			p.choice = labels[result.Index]
			return ui.Quit, nil
		case ui.PickChanged, ui.PickRejected:
			p.rejected = result.Kind == ui.PickRejected
			return ui.Redraw, nil
		}
	case printID:
		if confirmed == printID {
			p.choice = p.review
			return ui.Quit, nil
		}
	case cancelID:
		if confirmed == cancelID {
			return p.setReview("")
		}
	}
	// Held feedback changes even when keyboard focus stays put.
	if r.Consumed || r.Focused == reviewID || r.Focused == printID || r.Focused == cancelID {
		return ui.Redraw, nil
	}
	return ui.Ignore, nil
}

// Keep the keyboard target in the router while the window is inactive.
func active(s *ui.Surface) bool {
	frame, live := s.FrameInfo()
	return !live || frame.Focused
}

func (p *projects) Draw(s *ui.Surface) error {
	theme := ui.DuskTheme()
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	i, selected, err := p.picker.Selected()
	if err != nil {
		return err
	}
	area := s.Area()
	search := area
	var review, footer ui.Rect
	if area.Width >= 24 && area.Height >= 10 {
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
		left := panes[0]
		if left.Height >= 5 {
			left.Height--
			if selected && !p.rejected {
				review = ui.Rect{X: left.X + 1, Y: left.Y + left.Height, Width: left.Width - 2, Height: 1}
			}
		}
		search, err = s.TitledPanel(left, "Projects", theme)
		if err != nil {
			return err
		}
		if err := drawDetails(s, panes[1], i, selected, theme); err != nil {
			return err
		}
		footer = bands[1]
	}

	// Register only the active layer. Closing the dialog restores focus
	// by ID even when the layout changed while the dialog was open.
	p.redrawModal = false
	var focused ui.FocusID
	if p.review == "" {
		// A rejected or missing choice returns focus to search. When only
		// space is missing, suspend Review so Enter cannot switch to Print.
		focused, err = p.focus.Sync(s, []ui.FocusRegion{
			{ID: searchID, Area: search},
			{ID: reviewID, Area: review, Capture: true, Disabled: !selected || p.rejected},
		}, false)
		if err != nil {
			return err
		}
	}
	if err := p.picker.Draw(s, search, focused == searchID && active(s), theme); err != nil {
		return err
	}
	if review.Height > 0 {
		if err := p.button(s, review, "Review", reviewID, focused, theme); err != nil {
			return err
		}
	}
	if footer.Height > 0 {
		keys := "Type to filter   ↑↓ Select   Enter Print   Esc Quit"
		switch {
		case p.review != "":
			keys = "Tab Swap   Esc Cancel"
		case focused == 0:
			keys = "Tab Filter  Esc Quit"
		case focused == reviewID:
			keys = "Enter Review  Tab Back"
		case area.Width < 34:
			keys = "Enter Print  Esc Quit"
		case area.Width < 51:
			keys = "↑↓ Select   Enter Print   Esc Quit"
		case area.Width >= 63:
			keys += "   Tab Focus"
		}
		if err := s.Label(footer, keys, ui.AlignCenter, theme); err != nil {
			return err
		}
	}
	if p.review != "" {
		return p.dialog(s, theme)
	}
	return nil
}

func (p *projects) button(s *ui.Surface, area ui.Rect, label string, id, focused ui.FocusID, theme ui.Theme) error {
	state := ui.ButtonNormal
	if focused == id && active(s) {
		state = ui.ButtonFocused
		held, err := p.focus.Pressed()
		if err != nil {
			return err
		}
		if held == id {
			state = ui.ButtonPressed
		}
	}
	return s.ButtonState(area, label, state, theme)
}

func (p *projects) dialog(s *ui.Surface, theme ui.Theme) error {
	area := s.Area()
	if area.Width < 16 || area.Height < 4 {
		// Even an empty dialog blocks the controls behind it.
		if _, err := p.focus.Sync(s, nil, true); err != nil {
			return err
		}
		if err := s.Clear(theme.BG); err != nil {
			return err
		}
		return s.Label(area, "Esc Cancel", ui.AlignCenter, theme)
	}
	box := area
	if box.Width > 40 {
		box.Width = 40
	}
	if box.Height > 6 {
		box.Height = 6
	}
	box.X, box.Y = (area.Width-box.Width)/2, (area.Height-box.Height)/2
	inside, err := s.TitledPanel(box, "Review project", theme)
	if err != nil {
		return err
	}
	rows, err := s.Rows(inside, 0, ui.Flex(1), ui.Fixed(1))
	if err != nil {
		return err
	}
	buttons, err := s.Columns(rows[1], 1, ui.Flex(1), ui.Flex(1))
	if err != nil {
		return err
	}
	focused, err := p.focus.Sync(s, []ui.FocusRegion{
		{ID: printID, Area: buttons[0], Capture: true, Modal: true},
		{ID: cancelID, Area: buttons[1], Capture: true, Modal: true},
	}, true)
	if err != nil {
		return err
	}
	if err := s.Label(rows[0], p.review, ui.AlignCenter, theme); err != nil {
		return err
	}
	if err := p.button(s, buttons[0], "Print", printID, focused, theme); err != nil {
		return err
	}
	return p.button(s, buttons[1], "Cancel", cancelID, focused, theme)
}

func drawDetails(s *ui.Surface, pane ui.Rect, i int, selected bool, theme ui.Theme) error {
	right, err := s.TitledPanel(pane, "Details", theme)
	if err != nil {
		return err
	}
	if !selected {
		return s.Label(right, "No selection", ui.AlignCenter, theme)
	}
	if right.Width >= 43 {
		right.X++
		right.Width -= 2
	}
	used, err := s.Markdown(right, "# "+labels[i]+"\n\n"+details[i], 0, theme)
	if err != nil {
		return err
	}
	return activity(s, right, used, i)
}

func run(snapshot *ui.SnapshotSize) error {
	picker, err := ui.NewPicker(labels)
	if err != nil {
		return err
	}
	defer picker.Close()
	focus, err := ui.NewFocusRouter(2)
	if err != nil {
		return err
	}
	defer focus.Close()
	app := &projects{picker: picker, focus: focus}
	if snapshot != nil {
		s, err := ui.New(snapshot.Width, snapshot.Height)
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
	term := ui.TerminalOptions{ControllingTTY: !ui.StandardTTY()}
	if err := ui.RunCLI(app, ui.Options{Mouse: true, Terminal: term}); err != nil {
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
	const usage = "usage: projects [--snapshot [WIDTH HEIGHT]]"
	snapshot, rest, err := ui.ParseSnapshot(os.Args[1:], 80, 12)
	switch {
	case err == nil && len(rest) == 0:
		err = run(snapshot)
	case len(os.Args) == 2 && (os.Args[1] == "--help" || os.Args[1] == "-h"):
		_, err = fmt.Println(usage + "\nType to filter. Use the arrows to select. Enter prints the label. Esc quits.\n" +
			"--snapshot  Print a preview (default 80 x 12) without opening a terminal.")
	default:
		fmt.Fprintln(os.Stderr, usage)
		os.Exit(1)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}
