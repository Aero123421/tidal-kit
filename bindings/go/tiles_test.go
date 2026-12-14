//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"math"
	"testing"
)

func TestTilesGeometry(t *testing.T) {
	area := Rect{5, 2, 16, 8}
	opts := TileOptions{MinWidth: 4, MinHeight: 3, GapX: 1, GapY: 1, First: 8}
	page, err := LayoutTiles(area, 11, opts)
	check(t, err)
	if page.Area() != area || page.Count() != 11 || page.First() != 6 || page.End() != 11 ||
		page.Columns() != 3 || page.Rows() != 2 || page.GapX() != 1 || page.GapY() != 1 {
		t.Fatal(page)
	}
	want := []Rect{
		{5, 2, 4, 3}, {10, 2, 5, 3}, {16, 2, 5, 3},
		{5, 6, 4, 4}, {10, 6, 5, 4},
	}
	for i, rect := range want {
		if got, ok := page.Rect(6 + i); !ok || got != rect {
			t.Fatal(i, got, ok)
		}
		for y := rect.Y; y < rect.Y+rect.Height; y++ {
			for x := rect.X; x < rect.X+rect.Width; x++ {
				if id, ok := page.Hit(x, y); !ok || id != 6+i {
					t.Fatal(x, y, id, ok)
				}
			}
		}
	}
	for _, index := range []int{-1, 5, 11, math.MaxInt} {
		if r, ok := page.Rect(index); ok || r != (Rect{}) {
			t.Fatal(index, r, ok)
		}
	}
	for _, xy := range [][2]int{{-1, 2}, {5, 1}, {9, 2}, {10, 5}, {16, 6}, {21, 2}, {5, 10}, {math.MaxInt, 3}} {
		if id, ok := page.Hit(xy[0], xy[1]); ok || id != 0 {
			t.Fatal(xy, id, ok)
		}
	}
}

func TestTilesNavigation(t *testing.T) {
	area := Rect{5, 2, 16, 8}
	opts := TileOptions{MinWidth: 4, MinHeight: 3, GapX: 1, GapY: 1, First: 4}
	page, err := LayoutTiles(area, 11, opts)
	check(t, err)
	if page.First() != 3 || page.End() != 9 {
		t.Fatal(page)
	}
	for _, tc := range []struct {
		from int
		key  KeyCode
		want int // -1 means no move.
	}{
		{3, Left, -1}, {5, Right, -1}, {9, Right, 10}, {1, Left, 0},
		{5, Down, 8}, {8, Down, 10}, {10, Up, 7}, {9, Down, -1},
		{7, PageUp, 1}, {5, PageUp, 2}, {3, PageDown, 9}, {8, PageDown, 10},
		{6, Home, 0}, {0, End, 10}, {10, End, -1}, {1, Tab, -1},
		{0, KeyCode(math.MaxUint32), -1}, {-1, End, -1}, {11, Home, -1},
	} {
		if got, ok := page.Step(tc.from, tc.key); ok != (tc.want >= 0) || ok && got != tc.want {
			t.Fatalf("Step(%d, %d) = %d, %v, want %d", tc.from, tc.key, got, ok, tc.want)
		}
	}
	reveal := 10
	opts.First, opts.Reveal = page.First(), &reveal
	last, err := LayoutTiles(area, 11, opts)
	check(t, err)
	if last.First() != 6 || last.End() != 11 {
		t.Fatal(last)
	}
	area.Width = 10
	reveal = 2
	opts.First = last.First()
	resized, err := LayoutTiles(area, 11, opts)
	check(t, err)
	if resized.Columns() != 2 || resized.First() != 2 || resized.End() != 6 || last.First() != 6 {
		t.Fatal(resized, last)
	}
	for item, first := range map[int]int{0: 0, 100: 8} {
		opts.Reveal = &item
		clamped, err := LayoutTiles(area, 11, opts)
		check(t, err)
		if clamped.First() != first {
			t.Fatal(item, clamped)
		}
	}
}

func TestTilesCapacity(t *testing.T) {
	opts := TileOptions{MinWidth: 2, MinHeight: 3, MaxColumns: 3, MaxRows: 2}
	for _, count := range []int{0, 1} {
		page, err := LayoutTiles(Rect{0, 0, 30, 20}, count, opts)
		check(t, err)
		if page.Columns() != 3 || page.Rows() != 2 || page.First() != 0 || page.End() != count {
			t.Fatal(page)
		}
	}
	tiny := Rect{MaxAxis - 1, MaxAxis - 1, 1, 1}
	huge := uint32(math.MaxUint32)
	opts.First = int(huge)
	page, err := LayoutTiles(tiny, int(huge), opts)
	check(t, err)
	if page.First() != int(huge)-1 || page.End() != int(huge) {
		t.Fatal(page)
	}
	if rect, ok := page.Rect(page.First()); !ok || rect != tiny {
		t.Fatal(rect, ok)
	}
	if index, ok := page.Hit(tiny.X, tiny.Y); !ok || index != int(huge)-1 {
		t.Fatal(index, ok)
	}
	if index, ok := page.Step(0, End); !ok || index != int(huge)-1 {
		t.Fatal(index, ok)
	}
}

func TestTilesEmpty(t *testing.T) {
	for _, area := range []Rect{{Width: 10}, {Height: 10}, {}} {
		page, err := LayoutTiles(area, 9, TileOptions{MinWidth: 2, MinHeight: 3, First: 4})
		check(t, err)
		if page.First() != 0 || page.End() != 0 || page.Columns() != 0 || page.Rows() != 0 {
			t.Fatal(page)
		}
		if _, ok := page.Rect(0); ok {
			t.Fatal(page)
		}
		if _, ok := page.Hit(0, 0); ok {
			t.Fatal(page)
		}
		if _, ok := page.Step(0, End); ok {
			t.Fatal(page)
		}
	}
}

func TestTilesInvalid(t *testing.T) {
	opts := TileOptions{MinWidth: 1, MinHeight: 1}
	area := Rect{0, 0, 20, 4}
	bad := func(r Rect, count int, o TileOptions) {
		t.Helper()
		if page, err := LayoutTiles(r, count, o); err != ErrRange || page != (Tiles{}) {
			t.Fatal(r, count, o, page, err)
		}
	}
	bad(Rect{-1, 0, 1, 1}, 4, opts)
	bad(Rect{MaxAxis, 0, 1, 1}, 4, opts)
	bad(area, -1, opts)
	bad(area, math.MaxInt, opts)
	bad(area, 4, TileOptions{MinWidth: 1})
	bad(area, 4, TileOptions{MinHeight: 1})
	bad(area, 4, TileOptions{MinWidth: 1, MinHeight: 1, MaxRows: MaxAxis + 1})
	bad(area, 4, TileOptions{MinWidth: 1, MinHeight: 1, GapX: MaxAxis + 1})
	max := uint32(math.MaxUint32)
	for _, v := range []int{-1, int(max), math.MaxInt} {
		opts.Reveal = &v
		bad(area, 4, opts)
	}
	opts.Reveal = nil
	opts.First = -1
	bad(area, 4, opts)
}

func BenchmarkTiles(b *testing.B) {
	const count = 1_000_000
	cursor := count - 2
	opts := TileOptions{MinWidth: 12, MinHeight: 3, GapX: 1, Reveal: &cursor}
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		page, err := LayoutTiles(Rect{2, 2, 80, 20}, count, opts)
		if err != nil {
			b.Fatal(err)
		}
		r, ok := page.Rect(cursor)
		if !ok {
			b.Fatal(page)
		}
		id, ok := page.Hit(r.X, r.Y)
		if !ok || id != cursor {
			b.Fatal(id)
		}
		if next, ok := page.Step(id, Right); !ok || next != cursor+1 {
			b.Fatal(next)
		}
	}
}
