//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"errors"
	"math"
	"strings"
	"testing"
)

func testGrid(t *testing.T, rows int, widths ...int) *DataGrid {
	t.Helper()
	g, err := NewDataGrid(rows, widths, 1)
	check(t, err)
	t.Cleanup(func() { _ = g.Close() })
	return g
}

func gridEvent(t *testing.T, g *DataGrid, e Event) GridResult {
	t.Helper()
	out, err := g.Handle(e)
	check(t, err)
	return out
}

func gridState(t *testing.T, g *DataGrid) GridState {
	t.Helper()
	st, err := g.State()
	check(t, err)
	return st
}

func checkGridCursor(t *testing.T, g *DataGrid, want Rect) {
	t.Helper()
	got, ok, err := g.CursorBounds()
	if err != nil || ok != (want != (Rect{})) || got != want {
		t.Fatalf("cursor bounds = %+v, %t, %v; want %+v", got, ok, err, want)
	}
}

func TestGridCursorActivation(t *testing.T) {
	s, g := surface(t), testGrid(t, 5, 6)
	enter := func(kind GridKind) {
		t.Helper()
		if got := gridEvent(t, g, Event{Kind: Key, Code: Enter}); got.Kind != kind {
			t.Fatalf("Enter = %+v, want kind %d", got, kind)
		}
	}
	down := func() { gridEvent(t, g, Event{Kind: Key, Code: Down}) }
	paint := func(area Rect) {
		t.Helper()
		check(t, g.WithLayout(s, area, func(GridFrame) error {
			checkGridCursor(t, g, Rect{})
			return nil
		}))
	}
	check(t, g.SetRows(5))
	checkGridCursor(t, g, Rect{})
	enter(GridActivate)
	paint(s.Area())
	checkGridCursor(t, g, Rect{0, 1, 6, 1})

	check(t, g.SetRows(5))
	checkGridCursor(t, g, Rect{})
	enter(GridIgnored)
	gridEvent(t, g, Event{Kind: Key, Code: Up}) // Already at the top.
	enter(GridIgnored)
	down()
	enter(GridActivate)
	checkGridCursor(t, g, Rect{})
	paint(s.Area())
	checkGridCursor(t, g, Rect{0, 2, 6, 1})

	paint(Rect{})
	checkGridCursor(t, g, Rect{})
	down()
	enter(GridIgnored)
	paint(s.Area())
	enter(GridActivate)
	checkGridCursor(t, g, Rect{0, 3, 6, 1})
	check(t, g.Close())
	if got, ok, err := g.CursorBounds(); err != ErrGridClosed || ok || got != (Rect{}) {
		t.Fatal(got, ok, err)
	}
}

func TestGridViewport(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(80, 5))
	const n = 1_000_000
	g := testGrid(t, n, 8, 12, 16, 10)
	headers := []string{"ID", "Owner", "Task", "Cost"}
	draw := func(first, end int, columns ...int) {
		t.Helper()
		i := 0
		check(t, g.Draw(s, s.Area(), headers, func(row, col int) (string, error) {
			if i >= (end-first)*len(columns) || row != first+i/len(columns) || col != columns[i%len(columns)] {
				t.Fatalf("unexpected cell (%d,%d) at %d", row, col, i)
			}
			i++
			return "x", nil
		}, GridOptions{Focused: true}))
		if i != (end-first)*len(columns) {
			t.Fatalf("visited %d cells", i)
		}
	}
	draw(0, 4, 0, 1, 2, 3)
	if got := gridEvent(t, g, Event{Kind: Key, Code: End, Mods: Ctrl | Shift}); got.Kind != GridChanged {
		t.Fatal(got)
	}
	st := gridState(t, g)
	if st.Row != n-1 || st.Column != 3 || st.RowStart != 0 || st.ColumnStart != 0 || st.RowEnd != n || st.ColumnEnd != 4 {
		t.Fatal(st)
	}
	draw(n-4, n, 0, 1, 2, 3)
	check(t, s.Resize(20, 5))
	draw(n-4, n, 0, 3)
	checkGridCursor(t, g, Rect{9, 4, 10, 1})
	check(t, g.Select(n-1, 0, false))
	checkGridCursor(t, g, Rect{0, 4, 8, 1})
	check(t, g.Select(n-1, 2, false))
	checkGridCursor(t, g, Rect{})
	check(t, g.Select(n-1, 3, false))
	check(t, s.Resize(1, 1))
	draw(n-1, n, 3)
	checkGridCursor(t, g, Rect{0, 0, 1, 1})
	if got := gridEvent(t, g, Event{Kind: Key, Code: Enter}); got != (GridResult{Kind: GridActivate, Row: n - 1, Column: 3}) {
		t.Fatal(got)
	}
	check(t, g.SetRows(0))
	draw(0, 0)
	checkGridCursor(t, g, Rect{})
	if st := gridState(t, g); st.Rows != 0 || st.RowEnd != 0 || st.ColumnEnd != 0 || st.Column != 3 {
		t.Fatal(st)
	}
	if g.Select(0, 0, false) != ErrRange {
		t.Fatal("selected phantom row")
	}
}

func TestGridClipAndLayout(t *testing.T) {
	s := surface(t)
	g := testGrid(t, 100, 4, 8)
	check(t, s.Fill(0, 0, 40, 8, '.', Style{}))
	area := Rect{X: 30, Y: 4, Width: 20, Height: 20}
	check(t, g.Draw(s, area, []string{"ID", "Name"}, func(row, col int) (string, error) {
		if col == 0 {
			return "7", nil
		}
		return "海", nil
	}, GridOptions{Alignments: []Alignment{AlignRight, AlignLeft}, Theme: DuskTheme(), Focused: true}))
	for _, v := range []struct {
		x, y int
		text string
	}{{29, 5, "."}, {30, 3, "."}, {33, 5, "7"}, {35, 5, "海"}} {
		c, ok, err := s.CellAt(v.x, v.y)
		if err != nil || !ok || c.Text() != v.text {
			t.Fatalf("at %+v: %+v %v", v, c, err)
		}
	}
	checkGridCursor(t, g, Rect{30, 5, 4, 1})
	var saved GridFrame
	check(t, g.WithLayout(s, area, func(f GridFrame) error {
		saved = f
		if f.Header != (Rect{30, 4, 9, 1}) || f.Body != (Rect{30, 5, 9, 3}) || f.Track != (Rect{39, 5, 1, 3}) || f.Thumb.Height != 1 ||
			f.First != 0 || f.End != 3 || f.Frozen != 1 || len(f.Spans) != 2 || f.Spans[0] != (GridSpan{0, 30, 4, 34}) || f.Spans[1] != (GridSpan{1, 35, 4, -1}) {
			t.Fatalf("%+v", f)
		}
		return s.Label(f.Header, "Jobs", AlignCenter, DefaultTheme())
	}))
	gridEvent(t, g, Event{Kind: Mouse, Button: MouseLeft, X: 35, Y: 7})
	gridEvent(t, g, Event{Kind: Mouse, Button: MouseNone, Action: Release, X: 35, Y: 7})
	if st := gridState(t, g); st.Row != 2 || st.Column != 1 {
		t.Fatal(st)
	}
	checkGridCursor(t, g, Rect{35, 7, 4, 1})
	check(t, g.WithLayout(s, Rect{}, func(f GridFrame) error {
		if len(f.Spans) != 0 || f.First != f.End || f.Header.Height != 0 || f.Body.Height != 0 {
			t.Fatalf("%+v", f)
		}
		return nil
	}))
	check(t, g.WithLayout(s, s.Area(), func(f GridFrame) error { f.Spans[0].X = 99; return nil }))
	if saved.Spans[0].X != 30 {
		t.Fatal("layout leaked mutable storage")
	}
}

func TestGridInput(t *testing.T) {
	s := surface(t)
	g := testGrid(t, 100, 6, 12)
	draw := func() {
		t.Helper()
		check(t, g.Draw(s, s.Area(), []string{"ID", "Owner"}, func(int, int) (string, error) { return "", nil }, GridOptions{}))
	}
	draw()
	send := func(e Event) GridResult { t.Helper(); return gridEvent(t, g, e) }
	click := Event{Kind: Mouse, Button: MouseLeft, X: 9, Y: 3}
	enter := Event{Kind: Key, Code: Enter}
	send(Event{Kind: Key, Code: End})
	send(click) // The click still sees the row on screen.
	send(Event{Kind: Mouse, Button: MouseNone, Action: Release, X: 9, Y: 3})
	if got := send(enter); got != (GridResult{Kind: GridActivate, Row: 2, Column: 1}) {
		t.Fatal(got)
	}
	check(t, g.SetRows(100))
	send(click)
	if got := send(enter); got.Kind == GridActivate {
		t.Fatal("stale click activated")
	}
	draw()
	if got := send(enter); got.Kind != GridActivate {
		t.Fatal(got)
	}
	if got := send(Event{Kind: Mouse, Button: MouseLeft, X: 8}); got != (GridResult{Kind: GridSort, Column: 1, Order: GridAscending}) || gridState(t, g).Order != GridUnsorted {
		t.Fatal(got)
	}
	check(t, g.SetSort(1, GridAscending))
	if got := send(Event{Kind: Key, Rune: 's'}); got != (GridResult{Kind: GridSort, Column: 1, Order: GridDescending}) {
		t.Fatal(got)
	}
	if got := send(Event{Kind: Key, Mods: Alt, Code: Right}); got != (GridResult{Kind: GridResized, Column: 1, Width: 13}) {
		t.Fatal(got)
	}
	draw()
	send(Event{Kind: Mouse, X: 6})
	if !gridState(t, g).Dragging {
		t.Fatal("missing resize drag")
	}
	if got := send(Event{Kind: Mouse, X: 8, Action: Move}); got.Kind != GridChanged {
		t.Fatal(got)
	}
	send(Event{Kind: Key, Code: Escape})
	if w, err := g.Width(0); err != nil || w != 6 || gridState(t, g).Dragging {
		t.Fatal(w, err)
	}
	send(Event{Kind: Mouse, X: 6})
	if got := send(Event{Kind: Mouse, X: 8, Action: Release}); got != (GridResult{Kind: GridResized, Width: 8}) {
		t.Fatal(got)
	}
}

func TestGridCallbackLifetime(t *testing.T) {
	s := surface(t)
	g := testGrid(t, 10, 8)
	other := *g
	errStop := errors.New("stop")
	draw := func(cell func(int, int) (string, error)) error {
		return g.Draw(s, s.Area(), []string{"ID"}, cell, GridOptions{})
	}
	value := func(int, int) (string, error) { return "OK", nil }
	check(t, draw(value))
	before, err := s.Snapshot()
	check(t, err)
	calls := 0
	err = draw(func(row, col int) (string, error) {
		calls++
		checkGridCursor(t, &other, Rect{})
		if st := gridState(t, &other); st.Rows != 10 {
			t.Fatal(st)
		}
		if err := other.WithLayout(s, s.Area(), nil); err != ErrGridBusy {
			t.Fatal(err)
		}
		if row == 1 {
			return "", errStop
		}
		return "hidden", nil
	})
	if err != errStop || calls != 2 {
		t.Fatal(err, calls)
	}
	if after, err := s.Snapshot(); err != nil || after != before {
		t.Fatal("partial draw", err)
	}
	gridEvent(t, g, Event{Kind: Mouse, Y: 3})
	if gridState(t, g).Row != 0 || gridEvent(t, g, Event{Kind: Key, Code: Enter}).Kind == GridActivate {
		t.Fatal("aborted draw had live targets")
	}
	checkGridCursor(t, g, Rect{})
	check(t, g.SetRows(10))
	gridEvent(t, g, Event{Kind: Key, Code: Down})
	if got := gridEvent(t, g, Event{Kind: Key, Code: Enter}); got.Kind != GridIgnored {
		t.Fatal("movement reactivated an aborted draw", got)
	}
	check(t, draw(value))
	func() {
		defer func() {
			if recover() != errStop {
				t.Fatal("lost panic")
			}
		}()
		_ = g.WithLayout(s, s.Area(), func(GridFrame) error { panic(errStop) })
	}()
	checkGridCursor(t, g, Rect{})
	check(t, draw(value))
	if err := g.WithLayout(s, s.Area(), func(GridFrame) error { return other.SetRows(9) }); err != ErrGridStale {
		t.Fatal(err)
	}
	checkGridCursor(t, g, Rect{})
	if err := g.WithLayout(s, s.Area(), func(GridFrame) error { return s.Resize(10, 3) }); err != ErrGridStale {
		t.Fatal(err)
	}
	if err := g.WithLayout(s, s.Area(), func(GridFrame) error {
		check(t, s.Resize(2, 2))
		return s.Resize(10, 3)
	}); err != ErrGridStale {
		t.Fatal("replaced surface", err)
	}
	check(t, draw(value))
	if err := g.WithLayout(s, s.Area(), func(GridFrame) error { return s.Close() }); err != ErrClosed {
		t.Fatal(err)
	}
	s = surface(t)
	err = g.WithLayout(s, s.Area(), func(GridFrame) error {
		done := make(chan error)
		go func() { done <- other.Close() }()
		_, _ = g.State()
		return <-done
	})
	if err != ErrGridClosed {
		t.Fatal(err)
	}
	if _, err := g.State(); err != ErrGridClosed {
		t.Fatal(err)
	}
}

func TestGridBounds(t *testing.T) {
	for _, widths := range [][]int{nil, {0}, {MaxAxis + 1}, make([]int, MaxGridColumns+1)} {
		if _, err := NewDataGrid(1, widths, 0); err != ErrRange {
			t.Fatal(err)
		}
	}
	widths := []int{4}
	if _, err := NewDataGrid(-1, widths, 0); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := NewDataGrid(1, widths, 2); err != ErrRange {
		t.Fatal(err)
	}
	max := uint32(math.MaxUint32)
	g := testGrid(t, int(max), widths...)
	widths[0] = 80
	if w, err := g.Width(0); err != nil || w != 4 {
		t.Fatal(w, err)
	}
	check(t, g.Select(int(max)-1, 0, false))
	s := surface(t)
	visited := 0
	check(t, g.Draw(s, Rect{Width: 10, Height: 3}, []string{"ID"}, func(row, col int) (string, error) {
		if row != int(max)-2+visited || col != 0 {
			t.Fatal(row, col)
		}
		visited++
		return "last", nil
	}, GridOptions{Focused: true}))
	if got := gridEvent(t, g, Event{Kind: Key, Code: Enter}); visited != 2 || got != (GridResult{Kind: GridActivate, Row: int(max) - 1}) {
		t.Fatal(visited, got)
	}
	if c, ok, err := s.CellAt(0, 2); err != nil || !ok || c.Style.Attrs&Reverse == 0 {
		t.Fatal(c, ok, err)
	}
	checkGridCursor(t, g, Rect{0, 2, 4, 1})
	check(t, g.Select(int(max)-3, 0, true))
	checkGridCursor(t, g, Rect{})
	if st := gridState(t, g); st.RowStart != int(max)-3 || st.RowEnd != int(max) {
		t.Fatal(st)
	}
	check(t, g.SetSort(-1, GridUnsorted))
	check(t, g.Freeze(0))
	check(t, g.SetWidth(0, MaxAxis))
	if w, err := g.Width(0); err != nil || w != MaxAxis || gridState(t, g).Frozen != 0 {
		t.Fatal(w, err)
	}
	if _, err := g.Width(1); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := g.Handle(Event{}); err != ErrRange {
		t.Fatal(err)
	}
	header := []string{"A"}
	area := s.Area()
	never := func(int, int) (string, error) { t.Fatal("unexpected callback"); return "", nil }
	for _, err := range []error{
		g.SetWidth(0, 0), g.SetWidth(0, MaxAxis+1), g.SetRows(int(max) + 1), g.Select(-1, 0, false), g.Select(int(max), 0, false),
		g.Freeze(2), g.SetSort(1, GridAscending), g.SetSort(0, 3), g.WithLayout(s, area, nil),
		g.Draw(s, area, nil, never, GridOptions{}), g.Draw(s, area, header, nil, GridOptions{}),
		g.Draw(s, area, header, never, GridOptions{Alignments: []Alignment{3}}),
		g.Draw(s, area, header, never, GridOptions{Alignments: []Alignment{}}),
		g.Draw(s, area, header, never, GridOptions{Theme: Theme{BG: 1 << 24}}),
	} {
		if err != ErrRange {
			t.Fatal(err)
		}
	}
	check(t, g.Draw(s, Rect{}, header, never, GridOptions{}))
	label := strings.Repeat("a", MaxGridBytes)
	if err := g.Draw(s, area, header, func(int, int) (string, error) { return label, nil }, GridOptions{}); err != ErrRange {
		t.Fatal(err)
	}
	check(t, g.SetRows(0))
	check(t, g.Draw(s, area, []string{""}, never, GridOptions{}))
}

func BenchmarkGridDraw(b *testing.B) {
	s, err := New(80, 24)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	g, err := NewDataGrid(1_000_000, []int{8, 12, 16, 10}, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer g.Close()
	headers := []string{"ID", "Owner", "Status", "Cost"}
	values := []string{"123", "海", "Ready", "5"}
	area := s.Area()
	opts := GridOptions{Alignments: []Alignment{AlignLeft, AlignLeft, AlignCenter, AlignRight}, Focused: true}
	cell := func(_, col int) (string, error) { return values[col], nil }
	if err := g.Draw(s, area, headers, cell, opts); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := g.Draw(s, area, headers, cell, opts); err != nil {
			b.Fatal(err)
		}
	}
}

func TestGridAppendRows(t *testing.T) {
	s, g := surface(t), testGrid(t, 3, 6, 12)
	check(t, g.SetSort(1, GridDescending))
	check(t, g.Select(2, 1, true))
	check(t, g.Draw(s, s.Area(), []string{"ID", "Owner"}, func(int, int) (string, error) { return "", nil }, GridOptions{}))
	before := gridState(t, g)
	check(t, g.AppendRows(0))
	check(t, g.AppendRows(2))
	before.Rows += 2
	if got := gridState(t, g); got != before {
		t.Fatalf("append changed state: %+v want %+v", got, before)
	}
	press := Event{Kind: Mouse, Button: MouseLeft, Action: Press, X: 1, Y: 5}
	if got := gridEvent(t, g, press); got.Kind != GridIgnored {
		t.Fatalf("unpainted new row: %+v", got)
	}
	press.Y = 2
	if got := gridEvent(t, g, press); got.Kind != GridChanged || gridState(t, g).Row != 1 {
		t.Fatalf("painted row: %+v", got)
	}
	if changed, err := g.CancelDrag(); err != nil || !changed || gridState(t, g) != before {
		t.Fatal(changed, err, gridState(t, g))
	}
	if g.AppendRows(-1) != ErrRange || g.AppendRows(math.MaxUint32) != ErrRange || gridState(t, g) != before {
		t.Fatal("invalid append changed state")
	}
	check(t, g.AppendRows(math.MaxUint32-before.Rows))
	if g.AppendRows(1) != ErrRange || gridState(t, g).Rows != math.MaxUint32 {
		t.Fatal("row count overflow")
	}
	check(t, g.Close())
	if g.AppendRows(0) != ErrGridClosed {
		t.Fatal("append to closed grid")
	}
	if changed, err := g.CancelDrag(); changed || err != ErrGridClosed {
		t.Fatal(changed, err)
	}
}

func TestGridCaptureReleaseAndLoss(t *testing.T) {
	s, g, r := surface(t), testGrid(t, 12, 6, 12), newRouter(t, 1)
	const id FocusID = 1
	area := Rect{Width: 20, Height: 5}
	syncGrid := func(capture bool) {
		t.Helper()
		_, err := r.Sync(s, []FocusRegion{{ID: id, Area: area, Capture: capture}}, false)
		check(t, err)
	}
	draw := func() {
		t.Helper()
		syncGrid(true)
		check(t, g.Draw(s, area, []string{"ID", "Owner"}, func(int, int) (string, error) { return "", nil }, GridOptions{}))
	}
	reconcile := func(wantRollback bool) {
		t.Helper()
		owner, err := r.Captured()
		check(t, err)
		rolledBack := false
		if gridState(t, g).Dragging && owner != id {
			rolledBack, err = g.CancelDrag()
			check(t, err)
		}
		if rolledBack != wantRollback {
			t.Fatalf("rollback %t, owner %d", rolledBack, owner)
		}
	}
	send := func(kind MouseAction, x int) GridResult {
		t.Helper()
		e := Event{Kind: Mouse, Button: MouseLeft, Action: kind, X: x}
		routed := route(t, r, e)
		if routed.Target != id {
			t.Fatal(routed)
		}
		// A release already dropped capture, but must reach the grid first.
		result := gridEvent(t, g, e)
		reconcile(false)
		return result
	}
	width := func(want int) {
		t.Helper()
		if w, err := g.Width(0); err != nil || w != want {
			t.Fatalf("width %d, want %d (%v)", w, want, err)
		}
	}
	draw()
	send(Press, 6)
	send(Move, 8)
	check(t, g.AppendRows(1))
	draw()
	if owner, err := r.Captured(); owner != id || err != nil || !gridState(t, g).Dragging {
		t.Fatal(owner, err)
	}
	width(8)
	if got := send(Release, 9); got != (GridResult{Kind: GridResized, Width: 9}) {
		t.Fatal(got)
	}
	width(9)
	if changed, err := g.CancelDrag(); err != nil || changed {
		t.Fatal(changed, err)
	}
	draw()
	send(Press, 9)
	send(Move, 23)
	if owner, err := r.Captured(); owner != id || err != nil {
		t.Fatal(owner, err)
	}
	syncGrid(false)
	reconcile(true)
	width(9)
	if st := gridState(t, g); st.Dragging || st.Rows != 13 {
		t.Fatal(st)
	}
	check(t, r.Close())
	if owner, err := r.Captured(); owner != 0 || err != ErrFocusClosed {
		t.Fatal(owner, err)
	}
}
