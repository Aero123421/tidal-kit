package main

import (
	"strings"
	"testing"

	ui "github.com/Aero123421/tidal-kit/bindings/go/v2"
)

func setupProjects(t *testing.T) (*projects, *ui.TestScreen) {
	t.Helper()
	picker, err := ui.NewPicker(labels)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = picker.Close() })
	focus, err := ui.NewFocusRouter(2)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = focus.Close() })
	app := &projects{picker: picker, focus: focus}
	screen, err := ui.NewTestScreen(app, 80, 12, ui.Options{Mouse: true})
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = screen.Close() })
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	return app, screen
}

func TestFilterPreviewAndChoose(t *testing.T) {
	app, screen := setupProjects(t)
	if err := screen.Feed([]byte("日本")); err != nil {
		t.Fatal(err)
	}
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if got, err := screen.Snapshot(); err != nil || !strings.Contains(got, details[1]) ||
		!strings.Contains(got, "guide.md · 7 days") || !strings.Contains(got, "+78   −13") {
		t.Fatalf("filtered grid=%q err=%v", got, err)
	}

	if err := screen.Feed([]byte("\r")); err != nil { // Enter
		t.Fatal(err)
	}
	if app.err != nil || app.choice != labels[1] {
		t.Fatalf("choice=%q err=%v", app.choice, app.err)
	}
}

func expectFrame(t *testing.T, app *projects, screen *ui.TestScreen, focus ui.FocusID, text string) {
	t.Helper()
	if _, _, err := screen.Step(0); err != nil {
		t.Fatal(err)
	}
	if app.err != nil || screen.Finished() {
		t.Fatalf("premature quit: %v", app.err)
	}
	if got, err := app.focus.Current(); err != nil || got != focus {
		t.Fatalf("focus=%d, want %d, err=%v", got, focus, err)
	}
	if got, err := screen.Snapshot(); err != nil || !strings.Contains(got, text) {
		t.Fatalf("want %q in %q, err=%v", text, got, err)
	}
}

func TestReviewCancelAndPrint(t *testing.T) {
	app, screen := setupProjects(t)
	if err := screen.Feed([]byte("日本\t\r\r")); err != nil {
		t.Fatal(err)
	}
	// A second Enter cannot print before the dialog is visible.
	expectFrame(t, app, screen, printID, "Review project")
	if err := screen.Feed([]byte("text\x1b[Z")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, cancelID, "Cancel")
	if err := screen.Feed([]byte(" \r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, reviewID, "Enter Review")
	if q, err := app.picker.Query(); err != nil || q != "日本" {
		t.Fatal(q, err)
	}
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, printID, "Print")
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if !screen.Finished() || app.choice != labels[1] || app.err != nil {
		t.Fatal(app.choice, app.err)
	}
}

func sendPointer(t *testing.T, screen *ui.TestScreen, action ui.MouseAction, x, y int) {
	t.Helper()
	if _, err := screen.Dispatch(ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: action, X: x, Y: y}); err != nil {
		t.Fatal(err)
	}
}

func TestReviewButtonGestures(t *testing.T) {
	app, screen := setupProjects(t)
	button := func(id ui.FocusID) ui.Rect {
		t.Helper()
		area, ok, err := app.focus.Bounds(id)
		if !ok || err != nil {
			t.Fatal(id, err)
		}
		return area
	}

	expectHeld := func(id ui.FocusID, text string, held bool) {
		t.Helper()
		expectFrame(t, app, screen, id, text)
		r := button(id)
		c, ok, err := screen.CellAt(r.X+r.Width/2, r.Y)
		if err != nil || !ok || (c.Style.Attrs&ui.Underline != 0) != held {
			t.Fatalf("button %d held=%v, cell=%+v ok=%v err=%v", id, held, c, ok, err)
		}
	}
	review := button(reviewID)
	sendPointer(t, screen, ui.Press, review.X, review.Y)
	expectHeld(reviewID, "Review", true)
	sendPointer(t, screen, ui.Move, 0, 0)
	expectHeld(reviewID, "Review", false)
	sendPointer(t, screen, ui.Move, review.X, review.Y)
	expectHeld(reviewID, "Review", true)
	sendPointer(t, screen, ui.Release, review.X, review.Y)
	expectFrame(t, app, screen, printID, "Review project")

	printButton, cancel := button(printID), button(cancelID)
	sendPointer(t, screen, ui.Press, printButton.X, printButton.Y)
	expectHeld(printID, "Print", true)
	sendPointer(t, screen, ui.Release, cancel.X, cancel.Y)
	expectFrame(t, app, screen, printID, "Review project")
	sendPointer(t, screen, ui.Press, printButton.X, printButton.Y)
	if err := screen.Resize(60, 16); err != nil {
		t.Fatal(err)
	}
	expectHeld(printID, "Print", false)
	moved := button(printID)
	sendPointer(t, screen, ui.Release, moved.X, moved.Y)
	expectFrame(t, app, screen, printID, "Review project")
	if app.choice != "" {
		t.Fatal(app.choice)
	}
}

func TestReviewPointerAndResize(t *testing.T) {
	app, screen := setupProjects(t)
	click := func(id ui.FocusID) {
		t.Helper()
		r, ok, err := app.focus.Bounds(id)
		if err != nil || !ok {
			t.Fatal(id, err)
		}
		sendPointer(t, screen, ui.Press, r.X, r.Y)
		sendPointer(t, screen, ui.Release, r.X, r.Y)
	}
	click(reviewID)
	expectFrame(t, app, screen, printID, "Review project")
	// A click on a list row behind the modal must not alter selection.
	if _, err := screen.Dispatch(ui.Event{Kind: ui.Mouse, Button: ui.MouseLeft, Action: ui.Press, X: 4, Y: 3}); err != nil {
		t.Fatal(err)
	}
	if i, ok, err := app.picker.Selected(); err != nil || !ok || i != 0 {
		t.Fatal(i, ok, err)
	}
	if err := screen.Resize(38, 17); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, printID, "Review project")
	click(cancelID)
	expectFrame(t, app, screen, reviewID, "Enter Review")
	click(reviewID)
	expectFrame(t, app, screen, printID, "Review project")
	if err := screen.Resize(12, 3); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, 0, "Esc Cancel")
	if err := screen.Feed([]byte("\r\t\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, 0, "Esc Cancel")
	if _, err := screen.Dispatch(ui.Event{Kind: ui.Key, Code: ui.Escape}); err != nil {
		t.Fatal(err)
	}
	// The modal's previous focus was Review. Until the user presses Tab
	// or Review reappears, Enter cannot print directly from the picker.
	expectFrame(t, app, screen, 0, "Filter")
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, 0, "Filter")
	if err := screen.Feed([]byte("\t")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, "Filter")
	if err := screen.Resize(80, 12); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, "Review")
	click(reviewID)
	expectFrame(t, app, screen, printID, "Review project")
	click(printID)
	if !screen.Finished() || app.choice != labels[0] || app.err != nil {
		t.Fatal(app.choice, app.err)
	}
}

func TestReviewRejectsStaleSelection(t *testing.T) {
	for _, events := range [][]ui.Event{
		nil,
		{{Kind: ui.Key, Code: ui.Tab}},
		{{Kind: ui.Focus}, {Kind: ui.Focus, Focused: true}},
	} {
		app, screen := setupProjects(t)
		if events != nil {
			if err := screen.Feed([]byte("\x1b[200~prefix")); err != nil {
				t.Fatal(err)
			}
			for _, event := range events {
				if _, err := screen.Dispatch(event); err != nil {
					t.Fatal(err)
				}
			}
			if app.pasting {
				t.Fatal("interrupted paste still active")
			}
			if err := screen.Feed([]byte("suffix\x1b[201~")); err != nil {
				t.Fatal(err)
			}
		} else if err := screen.Paste([]byte("bad\nline")); err != nil {
			t.Fatal(err)
		}
		if err := screen.Feed([]byte("\t\r")); err != nil {
			t.Fatal(err)
		}
		expectFrame(t, app, screen, searchID, "Edit or move")
		if app.review != "" || app.choice != "" {
			t.Fatal("accepted stale selection")
		}
		if err := screen.Feed([]byte("Release")); err != nil {
			t.Fatal(err)
		}
		expectFrame(t, app, screen, searchID, "Review")
	}
}

func TestReviewKeepsCancelAcrossHiddenControls(t *testing.T) {
	app, screen := setupProjects(t)
	if err := screen.Feed([]byte("\t\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, printID, "Print")
	if err := screen.Feed([]byte("\t")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, cancelID, "Cancel")
	for _, size := range [][2]int{{12, 3}, {8, 2}} {
		if err := screen.Resize(size[0], size[1]); err != nil {
			t.Fatal(err)
		}
		expectFrame(t, app, screen, 0, "Esc")
		if err := screen.Feed([]byte("\t\r")); err != nil {
			t.Fatal(err)
		}
	}
	if err := screen.Resize(80, 12); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, cancelID, "Cancel")
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, reviewID, "Enter Review")
}

func TestOneRowPickerConfirmsDisplayedResult(t *testing.T) {
	app, screen := setupProjects(t)
	for _, tc := range []struct {
		width  int
		footer string
	}{
		{24, "Enter Print  Esc Quit"},
		{34, "↑↓ Select   Enter Print   Esc Quit"},
		{51, "Type to filter   ↑↓ Select   Enter Print   Esc Quit"},
	} {
		if err := screen.Resize(tc.width, 10); err != nil {
			t.Fatal(err)
		}
		expectFrame(t, app, screen, searchID, tc.footer)
	}
	if err := screen.Resize(30, 1); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, labels[0])
	// A single row shares space between the filter and the painted choice.
	// Enter in the edit batch must wait until the new choice is visible.
	if err := screen.Feed([]byte("Release\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, labels[2])
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if !screen.Finished() || app.choice != labels[2] || app.err != nil {
		t.Fatal(app.choice, app.err)
	}
}

func TestOneRowPickerWaitsForEnoughColumns(t *testing.T) {
	app, screen := setupProjects(t)
	if err := screen.Resize(5, 1); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, "Grow")
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, "Grow")
	if err := screen.Resize(30, 1); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, searchID, labels[0])
	if err := screen.Feed([]byte("\r")); err != nil {
		t.Fatal(err)
	}
	if !screen.Finished() || app.choice != labels[0] || app.err != nil {
		t.Fatal(app.choice, app.err)
	}
}

func TestReviewSuspendsWhenClipped(t *testing.T) {
	app, screen := setupProjects(t)
	if err := screen.Feed([]byte("\t")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, reviewID, "Enter Review")
	if err := screen.Resize(24, 10); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, 0, "Tab Filter")
	if err := screen.Feed([]byte("\r ")); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, 0, "Tab Filter")
	if err := screen.Resize(80, 12); err != nil {
		t.Fatal(err)
	}
	expectFrame(t, app, screen, reviewID, "Enter Review")
}

func TestBlurPreservesSearchAndModalButDropsPress(t *testing.T) {
	app, screen := setupProjects(t)
	feed := func(keys string, id ui.FocusID, text string) {
		t.Helper()
		if err := screen.Feed([]byte(keys)); err != nil {
			t.Fatal(err)
		}
		expectFrame(t, app, screen, id, text)
	}
	feed("release", searchID, details[2])
	x, y, ok, err := screen.TextCursor()
	if err != nil || !ok {
		t.Fatal(ok, err)
	}
	feed("\x1b[Ostray\r", searchID, details[2])
	if _, _, ok, err := screen.TextCursor(); ok || err != nil {
		t.Fatal(ok, err)
	}
	feed("\x1b[I", searchID, details[2])
	if a, b, ok, err := screen.TextCursor(); !ok || a != x || b != y || err != nil {
		t.Fatal(a, b, ok, err)
	}
	feed("\t\r", printID, "Review project")
	button, ok, err := app.focus.Bounds(printID)
	if err != nil || !ok {
		t.Fatal(ok, err)
	}
	checkButton := func(want ui.Attrs) {
		t.Helper()
		cell, ok, err := screen.CellAt(button.X, button.Y)
		if err != nil || !ok || cell.Style.Attrs&(ui.Reverse|ui.Underline) != want {
			t.Fatal(cell, ok, err)
		}
	}
	sendPointer(t, screen, ui.Press, button.X, button.Y)
	expectFrame(t, app, screen, printID, "Review project")
	checkButton(ui.Reverse | ui.Underline)
	feed("\x1b[O\t\r", printID, "Review project")
	checkButton(0)
	if held, err := app.focus.Pressed(); held != 0 || err != nil {
		t.Fatal(held, err)
	}
	feed("\x1b[I", printID, "Review project")
	checkButton(ui.Reverse)
	sendPointer(t, screen, ui.Release, button.X, button.Y)
	feed("\t\r", reviewID, "Enter Review")
}
