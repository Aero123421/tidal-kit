//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"fmt"
	"math"
	"strings"
	"sync"
	"testing"
)

func ExampleDocument() {
	doc, err := NewDocument("Read\nKe\u0301y", 20, WrapWord)
	if err != nil {
		panic(err)
	}
	defer doc.Close()
	matches, err := doc.Find("ke", 0, 1)
	if err != nil {
		panic(err)
	}
	for _, m := range matches {
		row, col, ok, err := doc.Locate(m.Start)
		if err != nil {
			panic(err)
		}
		if ok {
			text, err := doc.SelectedText(m.Start, m.End)
			if err != nil {
				panic(err)
			}
			fmt.Println(row, col, text)
		}
	}
	// Output: 1 0 Ké
}

func newTestDocument(t testing.TB, text string, width int) *Document {
	t.Helper()
	doc, err := NewDocument(text, width, WrapWord)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = doc.Close() })
	return doc
}

func TestDocumentProse(t *testing.T) {
	const text = "海「空」へ"
	d, err := NewDocument(text, 6, WrapProse)
	check(t, err)
	defer d.Close()
	if n, err := d.Rows(); err != nil || n != 3 {
		t.Fatal(n, err)
	}
	check(t, d.Reflow(6, WrapWord))
	if n, err := d.Rows(); err != nil || n != 2 {
		t.Fatal(n, err)
	}
	check(t, d.Reflow(6, WrapProse))
	if row, ok, err := d.Row(1); err != nil || !ok || text[row.Start:row.End] != "「空」" {
		t.Fatal(row, ok, err)
	}

	s := surface(t)
	check(t, s.Resize(6, 3))
	const want = "海    \n「空」\nへ    "
	if n, err := WrappedHeight(text, 6, MaxText, WrapProse); err != nil || n != 3 {
		t.Fatal(n, err)
	}
	if n, err := s.WrappedText(s.Area(), text, 0, WrapProse, Style{}); err != nil || n != 3 {
		t.Fatal(n, err)
	}
	if got, err := s.Snapshot(); err != nil || got != want {
		t.Fatal(got, err)
	}
	check(t, s.Clear(0))
	if n, err := d.Draw(s, s.Area(), 0, Style{}, nil); err != nil || n != 3 {
		t.Fatal(n, err)
	}
	if got, err := s.Snapshot(); err != nil || got != want {
		t.Fatal(got, err)
	}
}

func TestDocumentCoordinates(t *testing.T) {
	const text = "ab cd\r\n海e\u0301\n"
	d := newTestDocument(t, text, 3)
	if rows, err := d.Rows(); err != nil || rows != 3 {
		t.Fatal(rows, err)
	}
	for i, want := range []DocumentRow{{0, 2, 3}, {3, 5, 7}, {7, 13, 14}} {
		if got, ok, err := d.Row(i); err != nil || !ok || got != want {
			t.Fatal(i, got, ok, err)
		}
	}
	for _, p := range [][3]int{{0, 0, 0}, {2, 0, 2}, {3, 1, 0}, {6, 1, 2}, {7, 2, 0}, {11, 2, 2}, {14, 2, 3}} {
		if row, col, ok, err := d.Locate(p[0]); err != nil || !ok || row != p[1] || col != p[2] {
			t.Fatal(p, row, col, ok, err)
		}
	}
	for _, x := range []int{0, 1} {
		if hit, ok, err := d.Hit(x, 2); err != nil || !ok || hit != (DocumentHit{7, 10, 0}) {
			t.Fatal(hit, ok, err)
		}
	}
	if _, ok, err := d.Hit(2, 0); err != nil || ok {
		t.Fatal(ok, err)
	}
	if _, ok, err := d.Row(3); err != nil || ok {
		t.Fatal(ok, err)
	}
	for _, r := range [][4]int{{6, 11, 5, 13}, {11, 6, 5, 13}, {11, 11, 10, 10}, {6, 6, 5, 5}} {
		if got, err := d.Selection(r[0], r[1]); err != nil || got != (DocumentRange{r[2], r[3]}) {
			t.Fatal(r, got, err)
		}
	}
	if got, err := d.SelectedText(11, 1); err != nil || got != text[1:13] {
		t.Fatal(got, err)
	}
	check(t, d.Reflow(1, WrapGlyph))
	row, _, ok, err := d.Locate(7)
	check(t, err)
	if !ok {
		t.Fatal("missing wide glyph")
	}
	if hit, ok, err := d.Hit(0, row); err != nil || !ok || hit != (DocumentHit{7, 10, 0}) {
		t.Fatal(hit, ok, err)
	}
	s := surface(t)
	if n, err := d.Draw(s, Rect{0, 0, 4, 1}, row, Style{}, nil); err != nil || n != 1 {
		t.Fatal(n, err)
	}
	if cell, _, err := s.CellAt(0, 0); err != nil || cell.Text() != "…" {
		t.Fatal(cell, err)
	}
}

func TestDocumentHiddenSearch(t *testing.T) {
	const text = "Ke\u0301 KE\x00ke"
	d := newTestDocument(t, text, 0)
	s := surface(t)
	for _, hidden := range []*Document{d, newTestDocument(t, "", 8)} {
		if n, err := hidden.Rows(); err != nil || n != 0 {
			t.Fatal(n, err)
		}
		if _, _, ok, err := hidden.Locate(0); err != nil || ok {
			t.Fatal(ok, err)
		}
		if _, ok, err := hidden.Hit(0, 0); err != nil || ok {
			t.Fatal(ok, err)
		}
		if n, err := hidden.Draw(s, Rect{0, 0, 8, 2}, 0, Style{}, nil); err != nil || n != 0 {
			t.Fatal(n, err)
		}
	}
	m, err := d.Find("ke", 0, 2)
	check(t, err)
	if len(m) != 2 || m[0] != (DocumentRange{0, 4}) || m[1] != (DocumentRange{7, 9}) {
		t.Fatal(m)
	}
	if got, err := d.SelectedText(m[0].End, m[0].Start); err != nil || got != text[:6] {
		t.Fatal(got, err)
	}
	dst := []DocumentRange{{}, {1, 1}}
	if n, err := d.FindInto("KE", m[1].End, dst); err != nil || n != 1 || dst[0] != (DocumentRange{10, 12}) || dst[1] != (DocumentRange{1, 1}) {
		t.Fatal(n, dst, err)
	}
	if n, err := d.FindInto("KE", 0, nil); err != nil || n != 0 {
		t.Fatal(n, err)
	}
	if got, err := d.Find("", 0, 4096); err != nil || len(got) != 0 {
		t.Fatal(got, err)
	}
	got, err := d.Text()
	check(t, err)
	check(t, d.Close())
	if got != text || m[0] != (DocumentRange{0, 4}) {
		t.Fatal(got, m)
	}
}

func TestDocumentDrawAndSpans(t *testing.T) {
	d := newTestDocument(t, "e\u0301abc", 0)
	s := surface(t)
	base := Style{FG: 1}
	link := Style{FG: 0xffffff, Attrs: Underline}
	active := Style{BG: 0xcc, Attrs: Bold}
	spans := []DocumentSpan{{0, 1, link, math.MaxUint32}, {1, 3, active, 7}}
	check(t, d.SetSpans(spans))
	spans[0] = DocumentSpan{}
	check(t, d.Reflow(4, WrapWord))
	_, err := s.Text(1, 1, "----", base)
	check(t, err)
	for _, h := range []struct {
		end  int
		want Style
	}{{3, active}, {1, link}} {
		highlight := DocumentSpan{1, h.end, active, 9}
		n, err := d.Draw(s, Rect{1, 1, 2, 4}, 0, base, &highlight)
		check(t, err)
		if n != 1 {
			t.Fatal(n)
		}
		for i, want := range []struct {
			text  string
			style Style
		}{{"e\u0301", h.want}, {"a", base}, {"-", base}} {
			c, ok, err := s.CellAt(i+1, 1)
			if err != nil || !ok || c.Style != want.style || c.Text() != want.text {
				t.Fatal(i, c, ok, err)
			}
		}
		if hit, ok, err := d.Hit(0, 0); err != nil || !ok || hit != (DocumentHit{0, 3, math.MaxUint32}) {
			t.Fatal(hit, ok, err)
		}
	}
	check(t, d.SetSpans(nil))
	if hit, ok, err := d.Hit(0, 0); err != nil || !ok || hit.Tag != 0 {
		t.Fatal(hit, ok, err)
	}
}

func TestDocumentRejectsInvalidInputs(t *testing.T) {
	for _, bad := range []struct {
		text  string
		width int
		wrap  Wrap
	}{
		{"\xff", 5, WrapWord}, {strings.Repeat("a", MaxText+1), 1, WrapWord},
		{"", MaxAxis + 1, WrapWord}, {"", 1, WrapNone}, {"", 1, Wrap(9)},
	} {
		if _, err := NewDocument(bad.text, bad.width, bad.wrap); err != ErrRange {
			t.Fatal(err)
		}
	}
	d := newTestDocument(t, "海a", 3)
	if d.Reflow(-1, WrapWord) != ErrRange || d.Reflow(0, WrapNone) != ErrRange {
		t.Fatal("invalid reflow")
	}
	for _, offset := range []int{-1, 2, 5, math.MaxInt} {
		if _, _, _, err := d.Locate(offset); err != ErrRange {
			t.Fatal(offset, err)
		}
		if _, err := d.Selection(0, offset); err != ErrRange {
			t.Fatal(offset, err)
		}
		if _, err := d.SelectedText(offset, 0); err != ErrRange {
			t.Fatal(offset, err)
		}
		if _, err := d.Find("a", offset, 1); err != ErrRange {
			t.Fatal(offset, err)
		}
	}
	for _, bad := range []struct {
		query string
		limit int
	}{{"\xff", 1}, {strings.Repeat("a", MaxQueryBytes+1), 2}, {"", 4097}, {"a", -1}} {
		if _, err := d.Find(bad.query, 0, bad.limit); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	span := DocumentSpan{0, 3, Style{}, 42}
	check(t, d.SetSpans([]DocumentSpan{span}))
	for _, bad := range [][]DocumentSpan{
		{{}}, {span, span}, {{3, 4, Style{}, 0}, span}, {{0, 4, Style{}, 0}, span},
		{{0, 3, Style{Attrs: 64}, 0}}, {{0, 3, Style{FG: 1 << 24}, 0}},
		{{0, 2, Style{}, 0}}, {{3, 5, Style{}, 0}}, {{-1, 3, Style{}, 0}},
		make([]DocumentSpan, 65537),
	} {
		if d.SetSpans(bad) != ErrRange {
			t.Fatal("accepted invalid spans")
		}
	}
	if hit, ok, err := d.Hit(0, 0); err != nil || !ok || hit.Tag != 42 {
		t.Fatal(hit, ok, err)
	}
	s := surface(t)
	area := Rect{0, 0, 3, 1}
	for _, bad := range []DocumentSpan{{2, 3, Style{}, 0}, {3, 0, Style{}, 0}, {0, 3, Style{BG: 1 << 24}, 0}, {0, 5, Style{}, 0}} {
		if _, err := d.Draw(s, area, 0, Style{}, &bad); err != ErrRange {
			t.Fatal(bad, err)
		}
	}
	if c, _, err := s.CellAt(0, 0); err != nil || c.Text() != " " {
		t.Fatal(c, err)
	}
	check(t, s.Close())
	if _, err := d.Draw(s, area, 0, Style{}, nil); err != ErrClosed {
		t.Fatal(err)
	}
}

func TestDocumentSharedLifetime(t *testing.T) {
	d := newTestDocument(t, "海ab", 4)
	alias := *d
	s := surface(t)
	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func(copy Document) {
			defer wg.Done()
			var out [2]DocumentRange
			for j := 0; j < 25; j++ {
				if _, err := copy.FindInto("a", 0, out[:]); err != nil && err != ErrDocumentClosed {
					t.Error(err)
				}
				if _, err := copy.Draw(s, Rect{0, 0, 5, 1}, 0, Style{}, nil); err != nil && err != ErrDocumentClosed {
					t.Error(err)
				}
				if err := copy.Reflow(j%5, WrapGlyph); err != nil && err != ErrDocumentClosed {
					t.Error(err)
				}
			}
			_ = copy.Close()
		}(alias)
	}
	wg.Wait()
	for _, closed := range []*Document{nil, {}, d, &alias} {
		if _, err := closed.Text(); err != ErrDocumentClosed {
			t.Fatal(err)
		}
		if _, err := closed.Draw(s, Rect{0, 0, 5, 1}, 0, Style{}, nil); err != ErrDocumentClosed {
			t.Fatal(err)
		}
		check(t, closed.Close())
	}
}

func BenchmarkDocumentViewport(b *testing.B) {
	d := newTestDocument(b, strings.Repeat("ab海\n", 1000), 8)
	s, err := New(8, 1)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	var out [2]DocumentRange
	_, _ = d.FindInto("海", 0, out[:])
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		_, _ = d.FindInto("海", 0, out[:])
		_, _, _ = d.Hit(3, 0)
		_, _, _, _ = d.Locate(2)
		_, _, _ = d.Row(0)
		_, _ = d.Selection(2, 5)
		_, _ = d.Draw(s, Rect{0, 0, 8, 1}, 0, Style{}, &DocumentSpan{Start: 2, End: 5})
	}
}
