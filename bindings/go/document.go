//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

import (
	"errors"
	"math"
	"sync"
	"unicode/utf8"
	"unsafe"
)

// ErrDocumentClosed reports use of a closed or uninitialized Document.
var ErrDocumentClosed = errors.New("tidal: closed document")

// DocumentRange is a half-open byte range [Start, End) in the original UTF-8.
type DocumentRange struct{ Start, End int }

// DocumentRow displays [Start, End). Next skips discarded spaces or a hard
// line break. A final line break does not add an extra row.
type DocumentRow struct{ Start, End, Next int }

// DocumentHit identifies a complete display glyph and its application tag.
// Untagged glyphs have tag zero.
type DocumentHit struct {
	Start, End int
	Tag        uint32
}

// DocumentSpan assigns a style and optional action tag to [Start, End).
type DocumentSpan struct {
	Start, End int
	Style      Style
	Tag        uint32
}

func (s DocumentSpan) native() C.tidal_doc_span {
	return C.tidal_doc_span{
		start: C.uint32_t(s.Start), end: C.uint32_t(s.End),
		fg: C.uint32_t(s.Style.FG), bg: C.uint32_t(s.Style.BG),
		attrs: C.uint32_t(s.Style.Attrs), tag: C.uint32_t(s.Tag),
	}
}

// Document indexes read-only text for wrapping, scrolling and hit testing.
// Offsets are UTF-8 byte positions at scalar boundaries. Rows and columns
// start at zero. Copies share a lock and lifetime. Call Close after use.
type Document struct{ state *documentState }

type documentState struct {
	mu     sync.Mutex
	ptr    *C.tidal_document
	length int

	// Reuse pointer-free native outputs under the lock, including on mouse moves.
	row       C.tidal_doc_row
	position  C.tidal_doc_position
	hit       C.tidal_doc_hit
	selection C.tidal_doc_range
	matches   []C.tidal_doc_range
	area      C.tidal_rect
	highlight C.tidal_doc_span
}

// NewDocument copies up to MaxText bytes of UTF-8. Width is in cells from
// zero through MaxAxis. Zero hides all rows while keeping the text searchable.
func NewDocument(text string, width int, wrap Wrap) (*Document, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	if len(text) > MaxText || !utf8.ValidString(text) || width < 0 || width > MaxAxis || !wrap.validForText() {
		return nil, ErrRange
	}
	ptr := C.tidal_document_create((*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), C.uint32_t(width), C.uint32_t(wrap))
	if ptr == nil {
		return nil, ErrMemory
	}
	return &Document{&documentState{ptr: ptr, length: len(text)}}, nil
}

func (d *Document) acquire() (*documentState, error) {
	if d == nil || d.state == nil {
		return nil, ErrDocumentClosed
	}
	st := d.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrDocumentClosed
	}
	return st, nil
}

// Close releases the document once across all copies.
func (d *Document) Close() error {
	st, err := d.acquire()
	if err == nil {
		C.tidal_document_destroy(st.ptr)
		st.ptr = nil
		st.matches = nil
		st.mu.Unlock()
	}
	return nil
}

// Rows returns the current wrapped row count.
func (d *Document) Rows() (int, error) {
	st, err := d.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.tidal_document_rows(st.ptr)
	if n > MaxText {
		return 0, ErrABI
	}
	return int(n), nil
}

// Reflow changes the width and wrap policy, preserving byte offsets and spans.
// On failure the previous layout remains usable.
func (d *Document) Reflow(width int, wrap Wrap) error {
	if width < 0 || width > MaxAxis || !wrap.validForText() {
		return ErrRange
	}
	st, err := d.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_document_reflow(st.ptr, C.uint32_t(width), C.uint32_t(wrap)) == math.MaxUint32 {
		return ErrMemory
	}
	return nil
}

// Row returns the displayed byte bounds or ok=false outside the layout.
func (d *Document) Row(row int) (bounds DocumentRow, ok bool, err error) {
	st, err := d.acquire()
	if err != nil {
		return bounds, false, err
	}
	defer st.mu.Unlock()
	if uint64(row) > math.MaxUint32 {
		return bounds, false, nil
	}
	switch C.tidal_document_row(st.ptr, C.uint32_t(row), &st.row) {
	case 0:
		return bounds, false, nil
	case 1:
		return DocumentRow{int(st.row.start), int(st.row.end), int(st.row.next)}, true, nil
	default:
		return bounds, false, ErrRange
	}
}

// Locate maps a byte offset to its row and cell, snapping inside a glyph to
// its start and discarded bytes or EOF to row end. Empty and hidden documents
// return ok=false. An invalid byte offset returns ErrRange.
func (d *Document) Locate(offset int) (row, column int, ok bool, err error) {
	st, err := d.acquire()
	if err != nil {
		return 0, 0, false, err
	}
	defer st.mu.Unlock()
	if offset < 0 || offset > st.length {
		return 0, 0, false, ErrRange
	}
	switch C.tidal_document_locate(st.ptr, C.uint32_t(offset), &st.position) {
	case 0:
		return 0, 0, false, nil
	case 1:
		return int(st.position.row), int(st.position.column), true, nil
	default:
		return 0, 0, false, ErrRange
	}
}

// Hit returns the glyph at a document cell or ok=false over empty space.
// Subtract the pane origin and add the first visible row before calling.
func (d *Document) Hit(column, row int) (hit DocumentHit, ok bool, err error) {
	st, err := d.acquire()
	if err != nil {
		return hit, false, err
	}
	defer st.mu.Unlock()
	if uint64(column) > math.MaxUint32 || uint64(row) > math.MaxUint32 {
		return hit, false, nil
	}
	switch C.tidal_document_hit(st.ptr, C.uint32_t(column), C.uint32_t(row), &st.hit) {
	case 0:
		return hit, false, nil
	case 1:
		return DocumentHit{int(st.hit.start), int(st.hit.end), uint32(st.hit.tag)}, true, nil
	default:
		return hit, false, ErrRange
	}
}

// SetSpans replaces up to 65,536 sorted, nonempty, non-overlapping ranges.
// The first span touching a glyph styles and tags the entire glyph. Pass nil
// to clear. Invalid spans leave the previous styles and tags in place.
func (d *Document) SetSpans(spans []DocumentSpan) error {
	if len(spans) > 65536 {
		return ErrRange
	}
	st, err := d.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	native := make([]C.tidal_doc_span, len(spans))
	for i, s := range spans {
		if s.Start < 0 || s.Start >= s.End || s.End > st.length || !s.Style.valid() {
			return ErrRange
		}
		native[i] = s.native()
	}
	if C.tidal_document_set_spans(st.ptr, unsafe.SliceData(native), C.uint32_t(len(native))) != 1 {
		return ErrRange
	}
	return nil
}

func (st *documentState) selected(anchor, cursor int) (DocumentRange, error) {
	if anchor < 0 || anchor > st.length || cursor < 0 || cursor > st.length ||
		C.tidal_document_selection(st.ptr, C.uint32_t(anchor), C.uint32_t(cursor), &st.selection) != 1 {
		return DocumentRange{}, ErrRange
	}
	return DocumentRange{int(st.selection.start), int(st.selection.end)}, nil
}

// Selection orders the endpoints and expands to whole display glyphs and
// CRLF pairs. An empty selection snaps left and remains empty.
func (d *Document) Selection(anchor, cursor int) (DocumentRange, error) {
	st, err := d.acquire()
	if err != nil {
		return DocumentRange{}, err
	}
	defer st.mu.Unlock()
	return st.selected(anchor, cursor)
}

func (st *documentState) text(start, end int) (string, error) {
	if start < 0 || start > end || end > st.length {
		return "", ErrABI
	}
	if start == end {
		return "", nil
	}
	data := C.tidal_document_data(st.ptr)
	if data == nil {
		return "", ErrABI
	}
	return C.GoStringN((*C.char)(unsafe.Add(unsafe.Pointer(data), start)), C.int(end-start)), nil
}

// Text copies the original UTF-8, including any hard line breaks.
func (d *Document) Text() (string, error) {
	st, err := d.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	return st.text(0, st.length)
}

// SelectedText copies the original bytes covered by Selection, including
// spaces and line breaks omitted from the wrapped layout.
func (d *Document) SelectedText(anchor, cursor int) (string, error) {
	st, err := d.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	r, err := st.selected(anchor, cursor)
	if err != nil {
		return "", err
	}
	return st.text(r.Start, r.End)
}

// Find searches from a byte offset using Unicode simple case folding.
// It returns up to limit (0..4096) non-overlapping, exact byte ranges, even
// for part of a glyph. Resume at the last End. The query must be UTF-8 of at
// most MaxQueryBytes. An empty query yields no matches.
func (d *Document) Find(query string, start, limit int) ([]DocumentRange, error) {
	return d.find(query, start, limit, nil)
}

// FindInto writes up to len(dst) matches (at most 4096) and returns the
// number written. The document reuses its native results buffer across calls.
func (d *Document) FindInto(query string, start int, dst []DocumentRange) (int, error) {
	found, err := d.find(query, start, len(dst), dst)
	return len(found), err
}

func (d *Document) find(query string, start, limit int, dst []DocumentRange) ([]DocumentRange, error) {
	if len(query) > MaxQueryBytes || limit < 0 || limit > 4096 {
		return nil, ErrRange
	}
	st, err := d.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	if start < 0 || start > st.length {
		return nil, ErrRange
	}
	if cap(st.matches) < limit {
		st.matches = make([]C.tidal_doc_range, limit)
	}
	n := C.tidal_document_find(st.ptr, (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(query))),
		C.uint32_t(len(query)), C.uint32_t(start), unsafe.SliceData(st.matches), C.uint32_t(limit))
	if n > C.uint32_t(limit) {
		return nil, ErrRange
	}
	if int(n) > len(dst) {
		dst = make([]DocumentRange, n)
	}
	for i, m := range st.matches[:n] {
		dst[i] = DocumentRange{int(m.start), int(m.end)}
	}
	return dst[:n], nil
}

// Draw paints from wrapped row first and returns the visible row count.
// A narrow area clips without reflow. Clear unused space separately.
// A non-nil highlight overrides span styles on touched glyphs without
// changing their tags. Its range may be empty.
func (d *Document) Draw(s *Surface, area Rect, first int, style Style, highlight *DocumentSpan) (int, error) {
	if !area.valid() || uint64(first) > math.MaxUint32 || !style.valid() {
		return 0, ErrRange
	}
	st, err := d.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	var h *C.tidal_doc_span
	if highlight != nil {
		if highlight.Start < 0 || highlight.Start > highlight.End || highlight.End > st.length || !highlight.Style.valid() {
			return 0, ErrRange
		}
		st.highlight = highlight.native()
		h = &st.highlight
	}
	surf, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer surf.mu.Unlock()
	st.area = area.native()
	n := C.tidal_document_draw(st.ptr, surf.ptr, &st.area, C.uint32_t(first),
		C.uint32_t(style.FG), C.uint32_t(style.BG), C.uint32_t(style.Attrs), h)
	if n == math.MaxUint32 {
		return 0, ErrRange
	}
	return int(n), nil
}
