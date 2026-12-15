//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"fmt"
	"math"
	"reflect"
	"strconv"
	"strings"
	"sync"
	"testing"
)

func TestFindLabelByteOffsets(t *testing.T) {
	for _, tc := range []struct {
		label, query string
		start, end   int
		ok           bool
	}{
		{"", "", 0, 0, true},
		{"海KſKS", "ks", 3, 8, true},
		{"xxks", "Kſ", 2, 4, true},
		{"Σσς", "ς", 0, 2, true},
		{"aß", "ss", 0, 0, false},
		{"e\u0301", "é", 0, 0, false},
		{"xÉ", "é", 1, 3, true},
		{"\x00\nSea", "\x00\ns", 0, 3, true},
		{"\xffOK", "ok", 1, 3, true},
		{"a\xffb", "ab", 0, 0, false},
		{"\xff", "\ufffd", 0, 0, false},
		{strings.Repeat("a", 240) + "Kſ", "Ks", 240, 245, true},
		{strings.Repeat("X", MaxQueryBytes), strings.Repeat("x", MaxQueryBytes), 0, MaxQueryBytes, true},
	} {
		start, end, ok, err := Find(tc.label, tc.query)
		if err != nil || ok != tc.ok || start != tc.start || end != tc.end {
			t.Fatalf("Find(%q,%q) = [%d,%d), %t, %v", tc.label, tc.query, start, end, ok, err)
		}
		var idx FilterIndex
		check(t, idx.Append(tc.label))
		count, err := idx.FilterInto(tc.query, nil)
		if err != nil || (count == 1) != tc.ok {
			t.Fatal(tc, count, err)
		}
	}
}

func ExampleExcerpt() {
	text := "abcde\tKſ\r\nuvwxy"
	start, end, ok, err := Find(text, "ks")
	if err != nil {
		panic(err)
	}
	if !ok {
		return
	}
	s, err := New(8, 1)
	if err != nil {
		panic(err)
	}
	defer s.Close()
	normal := Style{FG: 0xffffff}
	highlight := Style{FG: 0xffdd88, Attrs: Bold}
	row, err := s.DrawExcerpt(Rect{0, 0, 8, 1}, text, start, end, normal, highlight)
	if err != nil {
		panic(err)
	}
	snapshot, err := s.Snapshot()
	if err != nil {
		panic(err)
	}
	fmt.Println(snapshot, text[row.HitStart:row.HitEnd], row.HighlightStart, row.HighlightEnd)
	// Output: …e⇥Kſ↵u… Kſ 3 5
}

func TestExcerpt(t *testing.T) {
	text := "abcde\tKſ\r\nuvwxy"
	row, err := Excerpt(text, 6, 11, 8)
	check(t, err)
	want := ExcerptResult{
		Start: 4, End: 14, HitStart: 6, HitEnd: 11,
		HighlightStart: 3, HighlightEnd: 5, Cells: 8, Leading: true, Trailing: true, FullHit: true,
	}
	if row != want {
		t.Fatal(row)
	}
	text = "海e\u0301"
	row, err = Excerpt(text, 4, len(text), MaxAxis)
	check(t, err)
	if text[row.HitStart:row.HitEnd] != "e\u0301" || row.HighlightStart != 2 || row.HighlightEnd != 3 {
		t.Fatal(row)
	}
	for limit := 0; limit <= 1; limit++ {
		row, err = Excerpt(text, 0, 3, limit)
		check(t, err)
		if row != (ExcerptResult{HighlightEnd: limit, Cells: limit, Trailing: limit == 1}) {
			t.Fatal(row)
		}
	}
	row, err = Excerpt(text, 0, len(text), 2)
	check(t, err)
	if row.HitStart != 0 || row.HitEnd != 3 || row.FullHit || row.Trailing {
		t.Fatal(row)
	}
}

func TestDrawExcerpt(t *testing.T) {
	s, err := New(8, 2)
	check(t, err)
	defer s.Close()
	normal, accent := Style{FG: 0xffffff}, Style{FG: 0xffdd88, Attrs: Bold}
	area := Rect{0, 0, 8, 2}
	check(t, s.Fill(0, 0, 8, 2, '.', normal))
	text := "a\r\nb\t"
	row, err := s.DrawExcerpt(area, text, 2, 3, normal, accent)
	check(t, err)
	want, err := Excerpt(text, 2, 3, 8)
	check(t, err)
	if row != want || row.HitStart != 1 || row.HitEnd != 3 {
		t.Fatal(row)
	}
	checkStyle := func(x, y int, expected Style) {
		t.Helper()
		cell, ok, err := s.CellAt(x, y)
		if err != nil || !ok || cell.Style != expected {
			t.Fatal(x, y, cell, err)
		}
	}
	checkStyle(1, 0, accent)
	checkStyle(2, 0, normal)
	view, err := s.View(Rect{2, 1, 3, 1})
	check(t, err)
	for _, x := range []int{0, 2, 3} {
		row, err := view.DrawExcerpt(Rect{x, 0, 8, 2}, "a東京b", 1, 7, normal, accent)
		check(t, err)
		want, err := Excerpt("a東京b", 1, 7, 3-x)
		check(t, err)
		if row != want {
			t.Fatal(row)
		}
		if x == 0 {
			checkStyle(4, 1, normal)
		}
	}
	checkStyle(4, 1, accent)
	if _, err := s.DrawExcerpt(area, "海", 1, 3, normal, accent); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := s.DrawExcerpt(area, "海", 0, 3, normal, Style{FG: 1 << 24}); err != ErrRange {
		t.Fatal(err)
	}
	if got, err := s.Snapshot(); err != nil || got != "a↵b⇥....\n..東…..." {
		t.Fatal(got, err)
	}
	check(t, s.Resize(9, 2))
	if _, err := view.DrawExcerpt(area, text, 2, 3, normal, accent); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestExcerptInvalid(t *testing.T) {
	for _, args := range [][3]int{
		{0, 0, 1}, {0, 2, 1}, {1, 3, 1}, {3, 0, 1}, {-1, 3, 1},
		{0, math.MaxInt, 1}, {0, 3, -1}, {0, 3, MaxAxis + 1},
	} {
		if _, err := Excerpt("海", args[0], args[1], args[2]); err != ErrRange {
			t.Fatal(args, err)
		}
	}
	for _, text := range []string{"a\xff", strings.Repeat("a", MaxText+1)} {
		if _, err := Excerpt(text, 0, 1, 1); err != ErrRange {
			t.Fatal(err)
		}
	}
}

func TestFilterIndexUpdates(t *testing.T) {
	var idx FilterIndex
	if rows, err := idx.Filter("", nil); len(rows) != 0 || err != nil {
		t.Fatal(rows, err)
	}
	check(t, idx.Append("", "海Kſ", "k", "s"))
	check(t, idx.Append("\xffks\x00", "kS\n"))
	if idx.Len() != 6 {
		t.Fatal(idx.Len())
	}
	dst := []uint32{99, 99, 99, 99}
	n, err := idx.FilterInto("KS", dst[:2])
	if err != nil || n != 3 || !reflect.DeepEqual(dst, []uint32{1, 4, 99, 99}) {
		t.Fatal(n, err, dst)
	}
	if n, err := idx.FilterInto("ks", nil); n != 3 || err != nil {
		t.Fatal(n, err)
	}
	rows, err := idx.Filter("ks", nil)
	check(t, err)
	if !reflect.DeepEqual(rows, []uint32{1, 4, 5}) {
		t.Fatal(rows)
	}
	// The result belongs to the app. New searches can reuse the same
	// array even if the previous result was empty.
	first := &rows[0]
	rows, err = idx.Filter("missing", rows)
	if err != nil || len(rows) != 0 {
		t.Fatal(rows, err)
	}
	rows, err = idx.Filter("", rows)
	if err != nil || !reflect.DeepEqual(rows, []uint32{0, 1, 2, 3, 4, 5}) || first != &rows[0] {
		t.Fatal(rows, err)
	}
	check(t, idx.Reset("", "", ""))
	another, err := idx.Filter("", nil)
	if err != nil || !reflect.DeepEqual(another, []uint32{0, 1, 2}) || rows[5] != 5 {
		t.Fatal(another, err, rows)
	}
	check(t, idx.Reset())
	check(t, idx.Append("new"))
	if n, err := idx.FilterInto("NEW", dst); err != nil || n != 1 || dst[0] != 0 || dst[1] != 4 {
		t.Fatal(n, err, dst)
	}
}

func ExampleFilterIndex_FilterFrom() {
	var index FilterIndex
	if err := index.Append("build API", "deploy"); err != nil {
		panic(err)
	}
	hits, err := index.Filter("build", nil)
	if err != nil {
		panic(err)
	}
	first := index.Len()
	if err := index.Append("test", "Build docs"); err != nil {
		panic(err)
	}
	more, err := index.FilterFrom("build", first, nil)
	if err != nil {
		panic(err)
	}
	fmt.Println(append(hits, more...))
	// Output: [0 3]
}

func TestFilterFrom(t *testing.T) {
	var idx FilterIndex
	if n, err := idx.FilterFromInto("x", 0, nil); n != 0 || err != nil {
		t.Fatal(n, err)
	}
	check(t, idx.Append("ks", "x", "Kſ"))
	first := idx.Len()
	check(t, idx.Append("Kſ", "", "k", "s", "\xffKS\n\x00", "ks"))
	// Spare capacity for only the new rows is enough to reuse the buffer.
	dst := make([]uint32, idx.Len()-first)
	hits, err := idx.FilterFrom("ks", first, dst[:0])
	if err != nil || !reflect.DeepEqual(hits, []uint32{3, 7, 8}) || &hits[0] != &dst[0] {
		t.Fatal(hits, err)
	}
	hits, err = idx.FilterFrom("", first, hits)
	if err != nil || !reflect.DeepEqual(hits, []uint32{3, 4, 5, 6, 7, 8}) || &hits[0] != &dst[0] {
		t.Fatal(hits, err)
	}
	n, err := idx.FilterFromInto("ks", first, dst[:2])
	if err != nil || n != 3 || !reflect.DeepEqual(dst, []uint32{3, 7, 5, 6, 7, 8}) {
		t.Fatal(n, err, dst)
	}
	if n, err := idx.FilterFromInto("ks", first+1, nil); n != 2 || err != nil {
		t.Fatal(n, err)
	}
	if hits, err := idx.FilterFrom("", idx.Len(), dst); len(hits) != 0 || err != nil || dst[0] != 3 {
		t.Fatal(hits, err, dst)
	}
	check(t, idx.Reset("", "", ""))
	if hits, err := idx.FilterFrom("", 1, nil); err != nil || !reflect.DeepEqual(hits, []uint32{1, 2}) {
		t.Fatal(hits, err)
	}
}

func TestFilterFromValidation(t *testing.T) {
	var idx FilterIndex
	check(t, idx.Append("a", "a"))
	for _, tc := range []struct {
		query string
		first int
	}{
		{"", -1}, {"", 3}, {"", math.MaxInt}, {"\xff", 1}, {"\xff", 2}, {strings.Repeat("a", MaxQueryBytes+1), 2},
	} {
		dst := []uint32{99}
		if hits, err := idx.FilterFrom(tc.query, tc.first, dst); err != ErrRange || hits != nil || dst[0] != 99 {
			t.Fatal(tc.first, hits, err, dst)
		}
		if n, err := idx.FilterFromInto(tc.query, tc.first, dst); err != ErrRange || n != 0 || dst[0] != 99 {
			t.Fatal(tc.first, n, err, dst)
		}
	}
}

func TestFilterInvalidInputIsAtomic(t *testing.T) {
	var idx FilterIndex
	check(t, idx.Append("old"))
	for _, query := range []string{"\xff", strings.Repeat("x", MaxQueryBytes+1)} {
		if _, _, _, err := Find("old", query); err != ErrRange {
			t.Fatal(err)
		}
		dst := []uint32{42}
		if _, err := idx.Filter(query, dst); err != ErrRange || dst[0] != 42 {
			t.Fatal(err, dst)
		}
		if _, err := idx.FilterInto(query, dst); err != ErrRange || dst[0] != 42 {
			t.Fatal(err, dst)
		}
	}
	chunk := strings.Repeat("a", 1<<20)
	labels := make([]string, MaxFilterBytes/len(chunk)+1)
	for i := range labels {
		labels[i] = chunk
	}
	if err := idx.Append(labels[:len(labels)-1]...); err != ErrRange {
		t.Fatal(err)
	}
	if err := idx.Reset(labels...); err != ErrRange {
		t.Fatal(err)
	}
	if n, err := idx.FilterInto("old", nil); err != nil || n != 1 || idx.Len() != 1 {
		t.Fatal(n, err, idx.Len())
	}
}

func TestConcurrentFilterRebuild(t *testing.T) {
	var idx FilterIndex
	check(t, idx.Append("a", "b"))
	var wg sync.WaitGroup
	for i := 0; i < 3; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			var dst []uint32
			for j := 0; j < 150; j++ {
				hits, err := idx.Filter("A", dst)
				if err != nil || !(len(hits) == 1 && hits[0] == 0 || len(hits) == 2 && hits[0] == 1 && hits[1] == 2) {
					t.Errorf("partial index %v %v", hits, err)
					return
				}
				dst = hits
				var suffix [2]uint32
				n, err := idx.FilterFromInto("A", 1, suffix[:])
				if err != nil || !(n == 0 || n == 2 && suffix == [2]uint32{1, 2}) {
					t.Errorf("partial suffix %v %v %v", n, suffix, err)
					return
				}
			}
		}()
	}
	for j := 0; j < 150; j++ {
		check(t, idx.Reset("b", "a", "a"))
		check(t, idx.Reset("a", "b"))
	}
	wg.Wait()
}

func BenchmarkFilterIndex100K(b *testing.B) {
	var idx FilterIndex
	for i := 0; i < 100000; i++ {
		if err := idx.Append("jobs/" + strconv.Itoa(i) + "/Build API"); err != nil {
			b.Fatal(err)
		}
	}
	dst := make([]uint32, 0, idx.Len())
	b.ReportAllocs()
	b.SetBytes(int64(len(idx.data)))
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		hits, err := idx.Filter("99/build", dst)
		if err != nil || len(hits) != 1000 || hits[0] != 99 || hits[999] != 99999 {
			b.Fatal(len(hits), err)
		}
		dst = hits
	}
}

func BenchmarkFilterFromInto(b *testing.B) {
	for _, prefix := range []int{0, 100000} {
		b.Run("prefix="+strconv.Itoa(prefix), func(b *testing.B) {
			var idx FilterIndex
			labels := make([]string, prefix+16)
			for i := range labels {
				labels[i] = "jobs/Build API"
			}
			if err := idx.Append(labels...); err != nil {
				b.Fatal(err)
			}
			var dst [16]uint32
			b.ReportAllocs()
			b.ResetTimer()
			for i := 0; i < b.N; i++ {
				n, err := idx.FilterFromInto("build", prefix, dst[:])
				if err != nil || n != len(dst) || dst[0] != uint32(prefix) {
					b.Fatal(n, dst, err)
				}
			}
		})
	}
}
