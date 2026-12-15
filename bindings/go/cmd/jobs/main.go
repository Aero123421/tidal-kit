// Command jobs browses a generated or tab-separated queue on the controlling terminal and prints a chosen ID.
package main

import (
	"errors"
	"fmt"
	"io"
	"os"
	"strings"
	"unicode"
	"unicode/utf8"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

const (
	maxRows  = 100_000
	maxBytes = 16 << 20
	usage    = "usage: jobs [--tsv] [--snapshot [WIDTH HEIGHT]]"
	help     = usage + `
Browse 100000 sample jobs or pass --tsv to read redirected UTF-8 input.
Each row is ID<TAB>NAME<TAB>STATUS, without a header (up to 100000 rows, 16 MiB).
IDs use 1–64 ASCII letters, digits or #._:/-. Names and statuses use 1–4096
bytes each. Control characters are forbidden in fields.
Use arrows, PgUp/PgDn, Home/End or mouse. Enter prints the ID. Esc cancels.
--snapshot prints a preview (default 80×12) without opening a terminal.
`
)

type job struct{ id, name, status string }

func validID(id string) bool {
	if len(id) == 0 || len(id) > 64 {
		return false
	}
	for _, c := range id {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || strings.ContainsRune("#._:/-", c)) {
			return false
		}
	}
	return true
}

func validCell(cell string) bool {
	return len(cell) > 0 && len(cell) <= 4096 && utf8.ValidString(cell) && strings.IndexFunc(cell, unicode.IsControl) < 0
}

// Retain one bounded string. Each job borrows its three fields from it.
func readTSV(r io.Reader) ([]job, error) {
	var buf strings.Builder
	if _, err := io.Copy(&buf, io.LimitReader(r, maxBytes+1)); err != nil {
		return nil, errors.New("cannot read TSV input")
	}
	input := buf.String()
	if len(input) == 0 || len(input) > maxBytes {
		return nil, errors.New("expected 1 byte to 16 MiB of UTF-8 input")
	}
	count := strings.Count(input, "\n")
	if !strings.HasSuffix(input, "\n") {
		count++
	}
	if count > maxRows {
		return nil, errors.New("too many rows (maximum 100000)")
	}
	rows := make([]job, 0, count)
	for input != "" {
		line, rest, terminated := strings.Cut(input, "\n")
		if terminated {
			line = strings.TrimSuffix(line, "\r")
		}
		id, fields, _ := strings.Cut(line, "\t")
		name, status, ok := strings.Cut(fields, "\t")
		row := len(rows) + 1
		switch {
		case !ok || strings.Contains(status, "\t"):
			return nil, fmt.Errorf("TSV row %d: expected ID, name and status separated by tabs", row)
		case !validID(id):
			return nil, fmt.Errorf("TSV row %d: expected ID of 1-64 ASCII letters, digits or #._:/-", row)
		case !validCell(name):
			return nil, fmt.Errorf("TSV row %d: expected name of 1-4096 UTF-8 bytes without controls", row)
		case !validCell(status):
			return nil, fmt.Errorf("TSV row %d: expected status of 1-4096 UTF-8 bytes without controls", row)
		}
		rows = append(rows, job{id, name, status})
		input = rest
	}
	return rows, nil
}

type jobs struct {
	rows    []job
	list    *ui.VirtualList
	choice  string
	idWidth int
	screen  ui.Rect
}

func newJobs(rows []job) *jobs {
	n := len(rows)
	if rows == nil {
		n = maxRows
	}
	width := 10
	for _, row := range rows {
		if size := len(row.id) + 3; size > width {
			width = size
		}
	}
	return &jobs{list: ui.NewVirtualList(n), rows: rows, idWidth: width}
}

func (j *jobs) at(i int) job {
	if j.rows != nil {
		return j.rows[i]
	}
	names := [...]string{"Build API", "Test 日本語", "Publish docs", "Sync cache"}
	states := [...]string{"running", "queued", "done"}
	return job{fmt.Sprintf("#%06d", i+1), names[i%len(names)], states[i%len(states)]}
}

func (*jobs) FocusedInput() bool { return true }

func (j *jobs) Event(e ui.Event) ui.Action {
	if e.Kind == ui.Key && e.Mods == 0 {
		switch e.Code {
		case ui.Escape:
			return ui.Quit
		case ui.Enter:
			// Down and Enter can arrive before the next paint. Check
			// the actual candidate against the last screen dimensions.
			if i, ok := j.list.ActivationIndex(); ok {
				id := j.at(i).id
				if len(id) > j.screen.Width {
					return ui.Ignore
				}
				j.choice = id
				return ui.Quit
			}
		}
	}
	if j.list.Handle(e) {
		return ui.Redraw
	}
	return ui.Ignore
}

func (j *jobs) Draw(s *ui.Surface) error {
	theme := ui.DefaultTheme()
	if err := s.Clear(theme.BG); err != nil {
		return err
	}
	j.screen = s.Area()
	body := j.screen
	if body.Height >= 3 {
		bands, err := s.Rows(body, 0, ui.Fixed(1), ui.Flex(1), ui.Fixed(1))
		if err != nil {
			return err
		}
		i, _ := j.list.Selected()
		if j.rows != nil && len(j.rows[i].id) > 7 {
			id := j.rows[i].id
			if err := s.Label(bands[0], id, ui.AlignRight, theme); err != nil {
				return err
			}
			bands[0].Width -= len(id) + 1
			if bands[0].Width < 0 {
				bands[0].Width = 0
			}
		}
		title := fmt.Sprintf("Job queue   %d / %d", i+1, j.list.Len())
		theme.FG = theme.Accent
		if err := s.Label(bands[0], title, ui.AlignLeft, theme); err != nil {
			return err
		}
		compact, enter := "", "Enter"
		if len(j.at(i).id) > j.screen.Width {
			enter = ""
		}
		muted := ui.Style{FG: theme.Muted, BG: theme.BG}
		_, err = s.Hints(bands[2], []ui.Hint{
			{Key: "↑↓", Label: "Move", Compact: &compact, Priority: 1},
			{Key: "PgUp/PgDn", Label: "Page"},
			{Key: "Home/End", Label: "Jump"},
			{Key: enter, Label: "Print", Compact: &compact, Priority: 2},
			{Key: "Esc", Label: "Quit", Compact: &compact, Priority: 3},
		}, ui.HintStyle{Alignment: ui.AlignCenter, Gap: 3, Key: &muted, Label: &muted})
		if err != nil {
			return err
		}
		body = bands[1]
	}
	return j.list.Draw(s, body, j.drawJob)
}

// Only the visible jobs need formatting or a lookup in the backing store.
func (j *jobs) drawJob(s *ui.Surface, row ui.Rect, i int, selected bool) error {
	theme := ui.DefaultTheme()
	marker := " "
	active := false
	if selected {
		marker = ">"
		frame, live := s.FrameInfo()
		active = !live || frame.Focused
	}
	if active {
		theme.BG, theme.FG = theme.Selected, theme.Accent
		if err := s.Fill(row.X, row.Y, row.Width, 1, ' ', ui.Style{BG: theme.BG, FG: theme.FG}); err != nil {
			return err
		}
	} else if selected {
		theme.FG = theme.Muted
	}
	record := j.at(i)
	// IDs are ASCII. If the marker would clip the ID, use reverse video
	// to mark the current row, including in a monochrome terminal.
	if row.Width < len(record.id)+2 {
		style := ui.Style{FG: theme.FG, BG: theme.BG}
		text := record.id
		if selected {
			style.Attrs = ui.Underline
			if active {
				style.Attrs = ui.Reverse
			}
			if row.Width < len(record.id) {
				switch {
				case row.Width >= 17:
					text = fmt.Sprintf("Resize to %d cols", len(record.id))
				case row.Width >= 6:
					text = "Resize"
				case row.Width >= 4:
					text = "Grow"
				default:
					text = "↔"
				}
			}
		}
		return s.LabelStyle(row, text, ui.AlignLeft, style)
	}
	// Without a header, the row itself must fit the complete ID.
	width := j.idWidth
	if j.screen.Height >= 3 && width > row.Width/3 {
		width = row.Width / 3
	}
	if width < 10 {
		width = 10
	}
	if width >= row.Width {
		return s.Label(row, marker+" "+record.id, ui.AlignLeft, theme)
	}
	tracks := []ui.Track{ui.Fixed(width), ui.Flex(1)}
	if row.Width >= 32 && row.Width >= width+20 {
		tracks = append(tracks, ui.Fixed(10))
	}
	cols, err := s.Columns(row, 0, tracks...)
	if err != nil {
		return err
	}
	cols[0].Width-- // Keep a gutter for clipped IDs.
	if err := s.Label(cols[0], marker+" "+record.id, ui.AlignLeft, theme); err != nil {
		return err
	}
	if err := s.Label(cols[1], record.name, ui.AlignLeft, theme); err != nil {
		return err
	}
	if len(cols) == 3 {
		return s.Label(cols[2], record.status, ui.AlignRight, theme)
	}
	return nil
}

func run(args []string, stdin *os.File) (string, error) {
	if len(args) == 1 && args[0] == "--help" {
		return help, nil
	}
	snapshot, rest, err := ui.ParseSnapshot(args, 80, 12)
	tsv := len(rest) == 1 && rest[0] == "--tsv"
	if err != nil || (len(rest) > 0 && !tsv) {
		return "", errors.New(usage)
	}
	var rows []job
	if tsv {
		info, err := stdin.Stat()
		if err != nil || info.Mode()&os.ModeCharDevice != 0 {
			return "", errors.New("pipe or redirect TSV input into jobs --tsv")
		}
		rows, err = readTSV(stdin)
		if err != nil {
			return "", err
		}
	}
	app := newJobs(rows)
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
	if app.choice == "" {
		return "", nil
	}
	return app.choice + "\n", nil
}

func main() {
	text, err := run(os.Args[1:], os.Stdin)
	if err == nil {
		_, err = fmt.Print(text)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "jobs:", err)
		os.Exit(1)
	}
}
