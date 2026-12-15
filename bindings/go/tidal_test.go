//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

import (
	"bytes"
	"io"
	"math"
	"reflect"
	"strings"
	"sync"
	"testing"
	"time"
	"unicode/utf8"
	"unsafe"
)

func surface(t *testing.T) *Surface {
	t.Helper()
	s, err := New(40, 8)
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = s.Close() })
	return s
}

func check(t *testing.T, err error) {
	t.Helper()
	if err != nil {
		t.Fatal(err)
	}
}

func frame(t *testing.T, s *Surface) []byte {
	t.Helper()
	b, err := s.Render()
	check(t, err)
	return b
}

func TestLifetime(t *testing.T) {
	s := surface(t)
	alias := *s
	check(t, s.Clear(0x101010))
	check(t, s.Panel(0, 0, 40, 8, 0x555555, 0x101010))
	width, err := s.TextN(2, 2, 3, "A海! ", Style{FG: 0xffffff, Attrs: Bold | Underline})
	check(t, err)
	if width != 3 {
		t.Fatalf("width %d", width)
	}
	first := frame(t, s)
	if !bytes.Contains(first, []byte("A海")) || len(frame(t, s)) != 0 {
		t.Fatal("unexpected first frame or diff")
	}
	check(t, s.Invalidate())
	if !bytes.Equal(frame(t, s), first) {
		t.Fatal("invalidated frame changed")
	}
	check(t, s.Resize(80, 24))
	check(t, s.SetMode(Mono))
	if bytes.Contains(frame(t, s), []byte("38;")) {
		t.Fatal("unexpected color in mono")
	}
	check(t, alias.Close())
	check(t, s.Close())
	if _, err = s.Render(); err != ErrClosed || !bytes.Contains(first, []byte("A海")) {
		t.Fatal("native lifetime leaked into caller-owned frame")
	}
}

func TestBoundsAndText(t *testing.T) {
	s := surface(t)
	if _, err := New(1025, 1024); err != ErrSize {
		t.Fatal(err)
	}
	if s.Resize(0, 0) != ErrSize || s.Progress(0, 0, 3, math.NaN(), 0, 0) != ErrRange {
		t.Fatal("invalid dimensions or nonfinite fraction accepted")
	}
	if w, h := s.Size(); w != 40 || h != 8 {
		t.Fatal("failed resize changed grid")
	}
	if _, err := Width(strings.Repeat("x", MaxText+1)); err != ErrRange {
		t.Fatal("oversized text accepted")
	}
	if n, err := Width("e\u0301海"); err != nil || n != 3 {
		t.Fatal(n, err)
	}
	if n, err := s.Text(39, 1, "海", Style{}); n != 0 || err != nil {
		t.Fatal(n, err)
	}
	_, err := s.Text(0, 1, "abc\x00def\x1b]x\x07", Style{})
	check(t, err)
	f := frame(t, s)
	if !bytes.Contains(f, []byte("def")) || bytes.Contains(f, []byte("\x1b]")) || bytes.IndexByte(f, 0) >= 0 {
		t.Fatal("invalid control handling")
	}
}

func TestBatch(t *testing.T) {
	s, other := surface(t), surface(t)
	style := Style{FG: 0x4cc0a0, BG: 0x0b101b}
	cmd := []Command{
		{Op: OpFill, Width: 40, Height: 8, Ch: '.', Style: style},
		{Op: OpText, X: 1, Y: 1, Text: "Go", Style: style},
		{Op: OpText, X: 1, Y: 2, Text: "海", Style: style},
		{Op: OpLine, X: 3, Y: 14, X1: 70, Y1: 19, Style: style},
		{Op: OpProgress, X: 2, Y: 6, Width: 28, Value: 0.75, Style: style},
	}
	check(t, s.Batch(cmd))
	check(t, other.Fill(0, 0, 40, 8, '.', style))
	_, err := other.Text(1, 1, "Go", style)
	check(t, err)
	_, err = other.Text(1, 2, "海", style)
	check(t, err)
	check(t, other.Line(3, 14, 70, 19, style.FG))
	check(t, other.Progress(2, 6, 28, .75, style.FG, style.BG))
	if !bytes.Equal(frame(t, s), frame(t, other)) {
		t.Fatal("batch differs from immediate drawing")
	}
	cmd[0].Ch = 'X'
	cmd[1].X = -1
	if s.Batch(cmd) != ErrRange || len(frame(t, s)) != 0 {
		t.Fatal("partially applied invalid batch")
	}
}

func TestBatchReuse(t *testing.T) {
	s := surface(t)
	alias := *s
	cmd := []Command{{Op: OpText, Text: "secret"}, {Op: OpFill, Ch: '雪', Width: 2, Height: 1}}
	check(t, s.Batch(cmd))
	b := &s.state.batch
	table, text := b.table[:cap(b.table)], b.text[:cap(b.text)]
	checkReset := func() {
		t.Helper()
		if len(b.text) != 0 || len(b.table) != 0 ||
			unsafe.SliceData(b.text) != unsafe.SliceData(text) || unsafe.SliceData(b.table) != unsafe.SliceData(table) {
			t.Fatal("batch buffers replaced or left in use")
		}
		if len(bytes.Trim(table, "\x00"))+len(bytes.Trim(text, "\x00")) != 0 {
			t.Fatal("batch buffers retained command data")
		}
	}
	checkReset()
	check(t, alias.Batch(cmd[:1]))
	checkReset()
	cmd[1] = Command{Op: OpText, Text: strings.Repeat("X", MaxText)}
	if s.Batch(cmd) != ErrRange || s.Batch(make([]Command, 16385)) != ErrRange {
		t.Fatal("accepted oversized batch")
	}
	checkReset()
	check(t, alias.Close())
	if b.table != nil || b.text != nil {
		t.Fatal("closed surface retained batch storage")
	}
}

func BenchmarkBatch(b *testing.B) {
	s, err := New(160, 48)
	if err != nil {
		b.Fatal(err)
	}
	defer s.Close()
	cmd := make([]Command, 480)
	for i := range cmd {
		cmd[i] = Command{Op: OpText, X: i % 10 * 16, Y: i / 10, Width: 16, Text: "潮位 3.24 m"}
	}
	if err := s.Batch(cmd); err != nil {
		b.Fatal(err)
	}
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		if err := s.Batch(cmd); err != nil {
			b.Fatal(err)
		}
	}
}

type shortSink struct{}

func (shortSink) Write(p []byte) (int, error) { return len(p) - 1, nil }

func TestShortWrite(t *testing.T) {
	s := surface(t)
	if err := s.Present(shortSink{}); err != io.ErrShortWrite || len(frame(t, s)) == 0 {
		t.Fatal("short write did not force repaint")
	}
	if err := s.PresentInline(shortSink{}); err != io.ErrShortWrite {
		t.Fatal("expected a short inline write", err)
	}
	var out bytes.Buffer
	check(t, s.PresentInline(&out))
	if !bytes.HasPrefix(out.Bytes(), []byte("\r\x1b[0m\x1b[J")) || !bytes.HasSuffix(out.Bytes(), []byte("\r\x1b[7A")) {
		t.Fatal("missing full inline repaint")
	}
	if idle, err := s.RenderInline(); idle != nil || err != nil {
		t.Fatal("inline idle", idle, err)
	}
	if !bytes.HasPrefix(frame(t, s), []byte("\x1b[1;1H")) {
		t.Fatal("absolute output after inline")
	}
}

func TestLiveOutput(t *testing.T) {
	s, err := New(16, 2)
	check(t, err)
	defer s.Close()
	_, err = s.Text(0, 0, "Build 海  ", Style{})
	check(t, err)
	render := func(f LiveFrame) []byte {
		t.Helper()
		data, err := s.RenderLive(f)
		check(t, err)
		return data
	}
	if render(LiveFrame{Action: LiveClear}) != nil || render(LiveFrame{Plain: true}) != nil {
		t.Fatal("unexpected output before first update")
	}
	first := render(LiveFrame{})
	log := render(LiveFrame{Action: LiveLog, Text: "line\r\n\x1b[2J\x00\xff", Plain: true})
	if !utf8.Valid(log) || !bytes.HasSuffix(log, []byte("\n")) || bytes.ContainsAny(log[:len(log)-1], "\x1b\r\n\x00") {
		t.Fatalf("log was not a single sanitized line: %q", log)
	}
	if got := render(LiveFrame{Action: LiveFinish, Plain: true}); string(got) != "Build 海\n\n" {
		t.Fatalf("plain finish: %q", got)
	}
	for _, bad := range []LiveFrame{
		{Action: 42}, {Text: "unexpected"}, {Action: LiveFinish, Text: "extra", Plain: true},
		{Action: LiveLog, Text: strings.Repeat("x", MaxText+1)},
	} {
		if data, err := s.RenderLive(bad); err != ErrRange || data != nil {
			t.Fatal("invalid frame", err)
		}
	}
	if render(LiveFrame{Action: LiveClear, Plain: true}) != nil || render(LiveFrame{}) != nil {
		t.Fatal("plain or invalid input disturbed the VT diff")
	}
	logged := render(LiveFrame{Action: LiveLog, Text: "step"})
	if !bytes.Contains(logged, []byte("step")) || !bytes.Contains(logged, []byte("Build 海")) {
		t.Fatalf("missing log or repaint: %q", logged)
	}
	if len(render(LiveFrame{Action: LiveFinish})) == 0 || render(LiveFrame{Action: LiveClear}) != nil {
		t.Fatal("finish did not end the active block")
	}
	if !bytes.Equal(render(LiveFrame{}), first) || len(render(LiveFrame{Action: LiveClear})) == 0 {
		t.Fatal("status did not restart")
	}
	check(t, s.Close())
	if _, err := s.RenderLive(LiveFrame{}); err != ErrClosed || !bytes.Contains(first, []byte("Build 海")) {
		t.Fatal("output lifetime", err)
	}
}

func TestPresentLive(t *testing.T) {
	s := surface(t)
	if err := s.PresentLive(shortSink{}, LiveFrame{}); err != io.ErrShortWrite {
		t.Fatal("expected a short write", err)
	}
	var out bytes.Buffer
	check(t, s.PresentLive(&out, LiveFrame{}))
	if out.Len() == 0 {
		t.Fatal("failed write did not invalidate the frame")
	}
	check(t, s.PresentLive(shortSink{}, LiveFrame{})) // An idle update never calls Write.
}

func TestConcurrentAliases(t *testing.T) {
	s := surface(t)
	var group sync.WaitGroup
	for i := 0; i < 8; i++ {
		group.Add(1)
		go func(a Surface) {
			defer group.Done()
			for j := 0; j < 25; j++ {
				_, _ = a.Render()
				_, _ = a.Snapshot()
				_, _ = a.Text(0, 0, "Hello", Style{})
				_ = a.Batch([]Command{{Op: OpText, Text: "波"}})
			}
			_ = a.Close()
		}(*s)
	}
	group.Wait()
	if err := s.Clear(0); err != ErrClosed {
		t.Fatalf("expected ErrClosed, got %v", err)
	}
}

func TestEvents(t *testing.T) {
	var parser Parser
	var out []Event
	emit := func(e Event) { out = append(out, e) }
	for _, b := range []byte("波\x1b[1;5A\x1b[<0;3;2M\x1b[200~\x03\x1b[201~\x1b") {
		parser.Feed([]byte{b}, emit)
	}
	parser.Timeout(emit)
	if len(out) != 7 || out[0].Rune != '波' || out[1].Code != Up || out[1].Mods != Ctrl ||
		out[2].Kind != Mouse || out[2].X != 2 || out[2].Y != 1 ||
		out[3].Kind != PasteBegin || out[4].Kind != PasteByte || out[4].Byte != 3 ||
		out[5].Kind != PasteEnd || out[6].Code != Escape {
		t.Fatalf("events %+v", out)
	}
}

func BenchmarkParser(b *testing.B) {
	var p Parser
	p.Reset()
	n := 0
	emit := func(Event) { n++ }
	data := []byte("abc波\x1b[A\x1b[200~q\x1b[201~")
	b.SetBytes(int64(len(data)))
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		p.Feed(data, emit)
	}
	if n != b.N*8 {
		b.Fatal(n)
	}
}

func TestHangulAndLongEmoji(t *testing.T) {
	const source = "한🧑🏻‍❤️‍💋‍🧑🏼"
	s := surface(t)
	check(t, s.Resize(4, 1))
	w, err := Width(source)
	check(t, err)
	n, err := s.Text(0, 0, source, Style{})
	check(t, err)
	snapshot, err := s.Snapshot()
	check(t, err)
	if w != 4 || n != 4 || snapshot != source {
		t.Fatalf("width %d painted %d snapshot %q", w, n, snapshot)
	}
	if !bytes.Contains(frame(t, s), []byte("🧑🏻‍❤️‍💋‍🧑🏼")) || len(frame(t, s)) != 0 {
		t.Fatal("missing emoji or unexpected idle output")
	}
}

func TestSnapshotSVG(t *testing.T) {
	s, err := New(8, 1)
	check(t, err)
	defer s.Close()
	frame(t, s)
	_, err = s.Text(0, 0, "海<&⠉", Style{FG: 0x123456})
	check(t, err)
	first, err := s.SnapshotSVG(SVGOptions{})
	check(t, err)
	for _, token := range []string{"<svg ", `viewBox="0 0 80 20"`, "#123456", "海", "&lt;", "&amp;", "⠉"} {
		if !strings.Contains(first, token) {
			t.Fatalf("missing %q in %q", token, first)
		}
	}
	dots, err := s.SnapshotSVG(SVGOptions{VectorDots: true})
	check(t, err)
	if strings.Count(dots, "<circle ") != 2 || strings.Contains(dots, "⠉") {
		t.Fatal(dots)
	}
	if !bytes.Contains(frame(t, s), []byte("海")) {
		t.Fatal("SVG consumed the pending diff")
	}
	check(t, s.SetMode(Mono))
	frame(t, s)
	mono, err := s.SnapshotSVG(SVGOptions{})
	check(t, err)
	if strings.Contains(mono, "#123456") || len(frame(t, s)) != 0 {
		t.Fatal("SVG ignored the output mode or invalidated the diff")
	}
	check(t, s.Close())
	if _, err := s.SnapshotSVG(SVGOptions{}); err != ErrClosed || !strings.Contains(first, "⠉") {
		t.Fatal("SVG lifetime", err)
	}
}

func TestSnapshot(t *testing.T) {
	s := surface(t)
	check(t, s.Resize(6, 2))
	style := Style{Attrs: Bold}
	_, err := s.Text(1, 0, "海e\u0301", style)
	check(t, err)
	_, err = s.Text(0, 1, "👩‍💻!", style)
	check(t, err)
	first, err := s.Snapshot()
	check(t, err)
	const want = " 海e\u0301  \n👩‍💻!   "
	if first != want || len(frame(t, s)) == 0 {
		t.Fatalf("snapshot %q or initial frame lost", first)
	}
	again, err := s.Snapshot()
	check(t, err)
	if again != first || len(frame(t, s)) != 0 {
		t.Fatal("snapshot changed an idle frame")
	}
	_, err = s.Text(5, 1, "X", style)
	check(t, err)
	changed, err := s.Snapshot()
	check(t, err)
	if !strings.HasSuffix(changed, "X") || !bytes.Contains(frame(t, s), []byte("X")) || len(frame(t, s)) != 0 {
		t.Fatal("snapshot consumed a pending diff")
	}
	check(t, s.Resize(1, 1))
	blank, err := s.Snapshot()
	check(t, err)
	if blank != " " {
		t.Fatalf("blank grid %q", blank)
	}
	check(t, s.Close())
	if _, err := s.Snapshot(); err != ErrClosed || first != want {
		t.Fatal("snapshot lifetime")
	}
}

type noopApp struct{}

func (noopApp) Draw(*Surface) error { panic("unexpected draw") }
func (noopApp) Event(Event) Action  { panic("unexpected event") }

func TestInvalidAppInput(t *testing.T) {
	// Positive intervals require a Tick method.
	for _, interval := range []time.Duration{-1, 1, math.MaxInt64} {
		if err := Run(noopApp{}, Options{TickInterval: interval}); err != ErrRange {
			t.Fatal(err)
		}
	}
	for _, labels := range [][]string{nil, {"a\x00b"}, {"\xff"}, make([]string, 16385), {strings.Repeat("a", MaxText)}} {
		if _, _, err := Pick(labels); err != ErrRange {
			t.Fatal(err)
		}
	}
}

func TestFittedWidth(t *testing.T) {
	s := surface(t)
	for _, text := range []string{"A海", "e\u0301👩‍💻!", "a\xff", ""} {
		for limit := 0; limit <= 5; limit++ {
			got, err := FittedWidth(text, limit)
			check(t, err)
			want, err := s.TextN(0, 0, limit, text, Style{})
			check(t, err)
			if got != want || (text == "A海" && limit == 2 && got != 1) {
				t.Fatalf("FittedWidth(%q, %d) = %d, TextN painted %d", text, limit, got, want)
			}
		}
	}
	if _, err := FittedWidth("", -1); err != ErrRange {
		t.Fatal(err)
	}
	if _, err := FittedWidth(strings.Repeat("x", MaxText+1), 1); err != ErrRange {
		t.Fatal(err)
	}
}

func TestFitText(t *testing.T) {
	for _, tc := range []struct {
		text    string
		limit   int
		reserve bool
		want    TextFit
	}{
		{"", 0, true, TextFit{"", 0, false}},
		{"A", 0, false, TextFit{"", 0, true}},
		{"ab", 1, true, TextFit{"", 0, true}},
		{"abc", 2, false, TextFit{"ab", 2, true}},
		{"abc", 2, true, TextFit{"a", 1, true}},
		{"A海", 2, false, TextFit{"A", 1, true}},
		{"A海", 3, true, TextFit{"A海", 3, false}},
		{"e\u0301👩‍💻!", 3, false, TextFit{"e\u0301👩‍💻", 3, true}},
		{"A🇯🇵!", 3, true, TextFit{"A", 1, true}},
		{"A\r\nB", 2, false, TextFit{"A", 1, true}},
		{"a\xff\x00b", 3, false, TextFit{"a\xff\x00", 3, true}},
		{"ab" + strings.Repeat("\u0301", 12), 2, false, TextFit{"a", 1, true}},
	} {
		got, err := FitText(tc.text, tc.limit, tc.reserve)
		check(t, err)
		if got != tc.want {
			t.Fatalf("FitText(%q, %d, %t) = %+v, want %+v", tc.text, tc.limit, tc.reserve, got, tc.want)
		}
		if got.Prefix != "" && unsafe.StringData(got.Prefix) != unsafe.StringData(tc.text) {
			t.Fatal("FitText copied its input")
		}
		width, err := Width(got.Prefix)
		check(t, err)
		if got.Cells != width {
			t.Fatalf("FitText(%q) returned %d cells, measured %d", tc.text, got.Cells, width)
		}
	}
	if _, err := FitText("", -1, false); err != ErrRange {
		t.Fatal(err)
	}
	if math.MaxInt > math.MaxInt32 {
		limit := uint64(math.MaxUint32)
		if got, err := FitText("海", int(limit), true); err != nil || got != (TextFit{"海", 2, false}) {
			t.Fatal(got, err)
		}
		if _, err := FitText("海", int(limit+1), false); err != ErrRange {
			t.Fatal(err)
		}
	}
	text := strings.Repeat("x", MaxText)
	if got, err := FitText(text, 2, true); err != nil || got != (TextFit{"x", 1, true}) {
		t.Fatal(got, err)
	}
	if _, err := FitText(text+"x", 1, false); err != ErrRange {
		t.Fatal(err)
	}
}

func TestGraphemes(t *testing.T) {
	for _, want := range [][]string{
		{},
		{"A", "क्षि", "का", "x\u0301\u0302\u0303\u0304\u0305", "海", "\r\n", "\n"},
		{"🇮🇳", "🇯🇵", "👩🏾‍💻", "각"},
		{"\U0001e6c0\U0001e6e3", "B"}, // Tai Yo, added in Unicode 17.
		{"क्\u200c", "ष", "क्\u200dष"},
		{"\x00", "海", "\x80", "\xff", "\u0301", "�\u0301", "\xf0", "\x9f"},
	} {
		text := strings.Join(want, "")
		got, err := Graphemes(text)
		if err != nil || !reflect.DeepEqual(got, want) {
			t.Fatalf("Graphemes(%q) = %q, %v, want %q", text, got, err, want)
		}
	}
	// One editing unit can contain more marks than a terminal cell stores.
	long := "ab" + strings.Repeat("\u0301", (MaxText-2)/2)
	got, err := Graphemes(long)
	if err != nil || len(got) != 2 || got[0] != "a" || got[1] != long[1:] {
		t.Fatal("lost part of a long cluster", len(got), err)
	}
	if got, err := Graphemes(long + "x"); err != ErrRange || got != nil {
		t.Fatal("oversize", err)
	}
}
