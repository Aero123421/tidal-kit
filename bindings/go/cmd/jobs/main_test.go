package main

import (
	"os"
	"strings"
	"testing"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func TestSnapshot(t *testing.T) {
	got, err := run([]string{"--snapshot"}, nil)
	if err != nil {
		t.Fatal(err)
	}
	rows := strings.Split(got, "\n")
	if len(rows) != 12 || strings.TrimSpace(rows[0]) != "Job queue   1 / 100000" ||
		!strings.HasPrefix(rows[1], "> #000001 Build API") || !strings.HasSuffix(rows[1], "running") ||
		!strings.Contains(rows[2], "Test 日本語") || !strings.Contains(rows[10], "#000010") || !strings.Contains(rows[11], "Enter Print") {
		t.Fatalf("snapshot %q", got)
	}
	for i, row := range rows {
		if w, err := ui.Width(row); err != nil || w != 80 {
			t.Fatalf("row %d width %d err=%v", i, w, err)
		}
	}
}

func TestNavigateResizeAndPrint(t *testing.T) {
	app := newJobs(nil)
	screen, err := ui.NewTestScreen(app, 80, 12, ui.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	draw := func() string {
		t.Helper()
		if _, drew, err := screen.Step(0); err != nil || !drew {
			t.Fatal(drew, err)
		}
		grid, err := screen.Snapshot()
		if err != nil {
			t.Fatal(err)
		}
		return grid
	}
	draw()
	if err := screen.Feed([]byte("\x1b[F")); err != nil {
		t.Fatal(err)
	}
	if got := draw(); !strings.Contains(got, "> #100000") {
		t.Fatal(got)
	}
	for _, tc := range []struct {
		keys string
		bg   ui.Color
	}{
		{"\x1b[O\x1b[H\r", ui.DefaultTheme().BG},
		{"\x1b[I", ui.DefaultTheme().Selected},
	} {
		if err := screen.Feed([]byte(tc.keys)); err != nil || screen.Finished() {
			t.Fatal(err)
		}
		if got := draw(); !strings.Contains(got, "> #100000") {
			t.Fatal(got)
		}
		if cell, ok, err := screen.CellAt(0, 10); !ok || err != nil || cell.Style.BG != tc.bg {
			t.Fatal(cell, err)
		}
	}
	if err := screen.Resize(21, 4); err != nil {
		t.Fatal(err)
	}
	if got := draw(); !strings.Contains(got, "> #100000") || strings.Contains(got, "running") {
		t.Fatal(got)
	}
	// Wheel up three items, then select the second visible row.
	if err := screen.Feed([]byte("\x1b[<64;1;2M")); err != nil {
		t.Fatal(err)
	}
	if got := draw(); !strings.Contains(got, "> #099997") || !strings.Contains(got, "Test 日本語") {
		t.Fatal(got)
	}
	if err := screen.Feed([]byte("\x1b[<0;2;3M")); err != nil {
		t.Fatal(err)
	}
	if got := draw(); !strings.Contains(got, "> #099998 Test 日本語") {
		t.Fatal(got)
	}
	if err := screen.Resize(1, 1); err != nil {
		t.Fatal(err)
	}
	if got := draw(); got != "↔" {
		t.Fatal(got)
	}
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if screen.Finished() || app.choice != "" {
		t.Fatal("accepted an unreadable ID")
	}
	if err := screen.Resize(7, 1); err != nil {
		t.Fatal(err)
	}
	if got := draw(); got != "#099998" {
		t.Fatal(got)
	}
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if !screen.Finished() || app.choice != "#099998" {
		t.Fatal(app.choice)
	}
}

func TestTSVSelection(t *testing.T) {
	const id = "#Az09._:/-a-long-id"
	input := "job1\t 日本語 \t 完了 \r\njob1\tBuild\tqueued\n" + id + "\tPublish\trunning"
	rows, err := readTSV(strings.NewReader(input))
	if err != nil {
		t.Fatal(err)
	}
	if len(rows) != 3 || rows[0] != (job{"job1", " 日本語 ", " 完了 "}) || rows[1] != (job{"job1", "Build", "queued"}) {
		t.Fatalf("rows %#v", rows)
	}
	app := newJobs(rows)
	screen, err := ui.NewTestScreen(app, 20, 4, ui.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if err := screen.Feed([]byte("\x1b[F\r")); err != nil {
		t.Fatal(err)
	}
	if !screen.Finished() || app.choice != id {
		t.Fatal(app.choice)
	}
}

func TestTSVRejections(t *testing.T) {
	for _, input := range []string{
		"", "\n", "a\tb\tc\n\n", "a\tb\tc\r", "a\tb", "\tb\tc", "a\t\tc", "a\tb\t", "a\tb\tc\td",
		"a b\tb\tc", "日本\tb\tc", "a\t\xff\tc", "a\t\x00\tc", "a\t\x1b\tc", "a\tb\t\x7f", "a\tb\t\u009b",
		strings.Repeat("a", 65) + "\tb\tc", "a\t" + strings.Repeat("海", 1366) + "\tc", "a\tb\t" + strings.Repeat("x", 4097),
	} {
		if rows, err := readTSV(strings.NewReader(input)); err == nil || rows != nil {
			t.Fatalf("accepted %.40q", input)
		}
	}
}

func TestTSVDiagnostics(t *testing.T) {
	const first = "ok\t日本語\tdone\r\n"
	for _, tc := range []struct{ input, want string }{
		{"private\tname", "TSV row 1: expected ID, name and status separated by tabs"},
		{first + "a\tb\tc\tprivate", "TSV row 2: expected ID, name and status separated by tabs"},
		{first + "bad id\tprivate\tqueued", "TSV row 2: expected ID of 1-64 ASCII letters, digits or #._:/-"},
		{first + "a\tprivate\xff\tdone", "TSV row 2: expected name of 1-4096 UTF-8 bytes without controls"},
		{first + first + "a\tb\tprivate\x1b\n", "TSV row 3: expected status of 1-4096 UTF-8 bytes without controls"},
	} {
		if rows, err := readTSV(strings.NewReader(tc.input)); rows != nil || err == nil || err.Error() != tc.want {
			t.Errorf("got rows %v, error %v, want %q", rows, err, tc.want)
		}
	}
}

func TestTSVLimits(t *testing.T) {
	line := strings.Repeat("x", 64) + "\t" + strings.Repeat("x", 4096) + "\t" + strings.Repeat("y", 4096)
	if _, err := readTSV(strings.NewReader(line)); err != nil {
		t.Fatal(err)
	}
	for _, input := range []string{
		strings.Repeat("x\tn\ts\n", maxRows),
		strings.Repeat("x\t"+strings.Repeat("n", 4091)+"\ts\n", maxBytes/4096),
	} {
		if _, err := readTSV(strings.NewReader(input)); err != nil {
			t.Fatal(err)
		}
		if _, err := readTSV(strings.NewReader(input + "x\tn\ts")); err == nil {
			t.Fatal("accepted excessive input")
		}
	}
}

func TestJobArguments(t *testing.T) {
	if text, err := run([]string{"--help"}, nil); err != nil || !strings.Contains(text, "--tsv") {
		t.Fatal(text, err)
	}
	for _, args := range [][]string{{"--secret"}, {"--tsv", "--tsv"}, {"--snapshot", "--snapshot"}, {"--help", "--tsv"}} {
		if text, err := run(args, nil); text != "" || err == nil || strings.Contains(err.Error(), "secret") {
			t.Fatal(text, err)
		}
	}
	f, err := os.CreateTemp(t.TempDir(), "jobs")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if _, err := f.WriteString("abc\tTest 日本語\tqueued\r\n"); err != nil {
		t.Fatal(err)
	}
	for _, args := range [][]string{
		{"--tsv", "--snapshot"}, {"--snapshot", "--tsv"},
		{"--tsv", "--snapshot", "72", "6"}, {"--snapshot", "72", "6", "--tsv"},
	} {
		if _, err := f.Seek(0, 0); err != nil {
			t.Fatal(err)
		}
		text, err := run(args, f)
		if err != nil || !strings.Contains(text, "Job queue   1 / 1") || !strings.Contains(text, "> abc     Test 日本語") || !strings.Contains(text, "queued") {
			t.Fatal(text, err)
		}
	}
}

func TestJobsActivationAfterRefresh(t *testing.T) {
	app := newJobs(nil)
	screen, err := ui.NewTestScreen(app, 40, 4, ui.Options{})
	if err != nil {
		t.Fatal(err)
	}
	defer screen.Close()
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	app.list.SetLen(app.list.Len())
	// The second row was clicked before repaint. Enter must not print the first.
	if err := screen.Feed([]byte("\x1b[<0;2;3M\r")); err != nil {
		t.Fatal(err)
	}
	if screen.Finished() || app.choice != "" {
		t.Fatalf("submitted stale choice %q", app.choice)
	}
	if err := screen.Feed([]byte("\x1b[B")); err != nil {
		t.Fatal(err)
	}
	if _, drew, err := screen.Step(0); err != nil || !drew {
		t.Fatal(drew, err)
	}
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if !screen.Finished() || app.choice != "#000002" {
		t.Fatal(app.choice)
	}
}
