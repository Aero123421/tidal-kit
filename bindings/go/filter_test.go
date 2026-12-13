//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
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
