//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// A highlight lookup shouldn't allocate a Go output buffer for every row.
typedef struct { uint32_t bounds[2], status; } go_find_result;

static go_find_result go_find(const uint8_t *label, uint32_t length,
                              const uint8_t *query, uint32_t query_len) {
    go_find_result r = {0};
    r.status = tidal_find(label, length, query, query_len, r.bounds);
    return r;
}

// Keep per-row structs on the C stack for both layout and painting.
typedef struct { tidal_excerpt_result row; uint32_t ok; } go_excerpt_result;

static go_excerpt_result go_excerpt(const uint8_t *text, uint32_t len, uint32_t start,
                                    uint32_t end, uint32_t limit) {
    go_excerpt_result r = {0};
    r.ok = tidal_excerpt(text, len, start, end, limit, &r.row);
    return r;
}

static go_excerpt_result go_draw_excerpt(tidal_ctx *ctx, tidal_rect area, const uint8_t *text,
                                         uint32_t len, uint32_t start, uint32_t end,
                                         tidal_style normal, tidal_style highlight) {
    go_excerpt_result r = {0};
    r.ok = tidal_draw_excerpt(ctx, &area, text, len, start, end, &normal, &highlight, &r.row);
    return r;
}
*/
import "C"

import (
	"sync"
	"unicode/utf8"
	"unsafe"
)

const (
	MaxFilterBytes = 64 << 20 // Bytes in one label or an entire FilterIndex.
	MaxFilterRows  = 1 << 20
	MaxQueryBytes  = 512 // UTF-8 bytes for Find, TextArea, Document and FilterIndex queries.
)

// Find returns the half-open byte range of the first match in label.
// Matching uses simple Unicode 17.0.0 case folding without normalization or
// expansion. Matched bytes can differ in length from query. A label may
// contain arbitrary bytes, but invalid bytes never match. An empty query
// matches [0, 0). The query must be valid UTF-8 of at most MaxQueryBytes.
func Find(label, query string) (start, end int, ok bool, err error) {
	if len(label) > MaxFilterBytes || len(query) > MaxQueryBytes {
		return 0, 0, false, ErrRange
	}
	r := C.go_find((*C.uint8_t)(unsafe.Pointer(unsafe.StringData(label))), C.uint32_t(len(label)),
		(*C.uint8_t)(unsafe.Pointer(unsafe.StringData(query))), C.uint32_t(len(query)))
	switch r.status {
	case 0:
		return 0, 0, false, nil
	case 1:
		return int(r.bounds[0]), int(r.bounds[1]), true, nil
	default:
		return 0, 0, false, ErrRange
	}
}

// ExcerptResult describes one search result row. All ranges are half-open.
type ExcerptResult struct {
	Start, End                   int  // Visible bytes in the original text, excluding markers.
	HitStart, HitEnd             int  // Visible part of the expanded match in original bytes.
	HighlightStart, HighlightEnd int  // Cells relative to the row, possibly just the marker.
	Cells                        int  // Total width including any markers.
	Leading, Trailing            bool // Draw an ellipsis at each indicated edge.
	FullHit                      bool // The entire expanded match fits.
}

// Excerpt fits a nonempty byte range from Find into 0..MaxAxis cells.
// Text must be valid UTF-8 up to MaxText bytes. The match expands to whole
// graphemes and takes priority over omission markers. Render CRLF, CR and LF
// as one ↵ each and tab as ⇥. Invalid input returns ErrRange.
func Excerpt(text string, start, end, limit int) (ExcerptResult, error) {
	if !validExcerpt(text, start, end) || limit < 0 || limit > MaxAxis {
		return ExcerptResult{}, ErrRange
	}
	return excerptResult(C.go_excerpt((*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), C.uint32_t(start), C.uint32_t(end), C.uint32_t(limit)))
}

// DrawExcerpt paints an [Excerpt] on the first clipped row without padding.
// An empty area uses a zero-cell limit. Invalid input leaves the screen unchanged.
func (s *Surface) DrawExcerpt(area Rect, text string, start, end int, normal, highlight Style) (ExcerptResult, error) {
	if !area.valid() || !validExcerpt(text, start, end) || !normal.valid() || !highlight.valid() {
		return ExcerptResult{}, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return ExcerptResult{}, err
	}
	defer st.mu.Unlock()
	return excerptResult(C.go_draw_excerpt(st.ptr, area.native(), (*C.uint8_t)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), C.uint32_t(start), C.uint32_t(end), normal.native(), highlight.native()))
}

// DrawExcerpt applies [Surface.DrawExcerpt] in local coordinates.
func (c Canvas) DrawExcerpt(area Rect, text string, start, end int, normal, highlight Style) (ExcerptResult, error) {
	return c.surface.DrawExcerpt(c.absolute(area), text, start, end, normal, highlight)
}

func (s Style) native() C.tidal_style {
	return C.tidal_style{fg: C.uint32_t(s.FG), bg: C.uint32_t(s.BG), attrs: C.uint32_t(s.Attrs)}
}

func validExcerpt(text string, start, end int) bool {
	return len(text) <= MaxText && start >= 0 && start < end && end <= len(text)
}

func excerptResult(out C.go_excerpt_result) (ExcerptResult, error) {
	if out.ok != 1 {
		return ExcerptResult{}, ErrRange
	}
	r := out.row
	return ExcerptResult{
		Start: int(r.start), End: int(r.end),
		HitStart: int(r.hit_start), HitEnd: int(r.hit_end),
		HighlightStart: int(r.highlight_start), HighlightEnd: int(r.highlight_end),
		Cells: int(r.cells), Leading: r.leading != 0, Trailing: r.trailing != 0, FullHit: r.full_hit != 0,
	}, nil
}

// FilterIndex packs searchable labels while the app owns the records.
// Its zero value is an empty index. Methods are safe for concurrent use.
// Do not copy an index after first use. Keep related record changes and
// selection updates together on the UI goroutine.
type FilterIndex struct {
	mu      sync.RWMutex
	data    []byte
	offsets []uint32 // Zero, then the exclusive end of each label in data.
}

func (idx *FilterIndex) count() int {
	if len(idx.offsets) == 0 {
		return 0
	}
	return len(idx.offsets) - 1
}

// Len reports the number of indexed labels.
func (idx *FilterIndex) Len() int {
	idx.mu.RLock()
	defer idx.mu.RUnlock()
	return idx.count()
}

// Append copies labels in order. Empty labels, embedded NULs and arbitrary
// bytes are valid. Exceeding MaxFilterRows or MaxFilterBytes returns ErrRange
// and leaves the entire index unchanged.
func (idx *FilterIndex) Append(labels ...string) error { return idx.store(labels, false) }

// Reset replaces all labels, reusing storage. Reset() empties the index.
// As with Append, a rejected batch leaves the prior labels intact.
func (idx *FilterIndex) Reset(labels ...string) error { return idx.store(labels, true) }

// Grow once for a batch, geometrically for streams, never beyond the limit.
func growBounded[T any](buf []T, need, limit int) []T {
	if cap(buf) >= need {
		return buf
	}
	n := cap(buf) * 2
	if n < need {
		n = need
	}
	if n > limit {
		n = limit
	}
	grown := make([]T, len(buf), n)
	copy(grown, buf)
	return grown
}

func (idx *FilterIndex) store(labels []string, reset bool) error {
	idx.mu.Lock()
	defer idx.mu.Unlock()
	rows, size := idx.count(), len(idx.data)
	if reset {
		rows, size = 0, 0
	}
	if len(labels) > MaxFilterRows-rows {
		return ErrRange
	}
	for _, label := range labels {
		if len(label) > MaxFilterBytes-size {
			return ErrRange
		}
		size += len(label)
	}
	if reset {
		idx.data = idx.data[:0]
		idx.offsets = idx.offsets[:0]
	}
	if len(labels) == 0 {
		return nil
	}
	idx.data = growBounded(idx.data, size, MaxFilterBytes)
	idx.offsets = growBounded(idx.offsets, rows+len(labels)+1, MaxFilterRows+1)
	if len(idx.offsets) == 0 {
		idx.offsets = append(idx.offsets, 0)
	}
	for _, label := range labels {
		idx.data = append(idx.data, label...)
		idx.offsets = append(idx.offsets, uint32(len(idx.data)))
	}
	return nil
}

// Filter returns all original zero-based indices matching query, in order.
// It uses Find's matching rules. Pass nil for the first call, then the
// previous result to reuse its backing array. The caller owns the slice.
func (idx *FilterIndex) Filter(query string, reuse []uint32) ([]uint32, error) {
	return idx.FilterFrom(query, 0, reuse)
}

// FilterFrom is Filter over rows [first, Len()). It returns the original
// zero-based indices and skips earlier rows. Save Len before Append to
// search just the new batch when the query stays the same. first may
// equal Len, which gives an empty result.
func (idx *FilterIndex) FilterFrom(query string, first int, reuse []uint32) ([]uint32, error) {
	idx.mu.RLock()
	defer idx.mu.RUnlock()
	rows := idx.count()
	if first < 0 || first > rows || len(query) > MaxQueryBytes || !utf8.ValidString(query) {
		return nil, ErrRange
	}
	reuse = growBounded(reuse[:0], rows-first, MaxFilterRows)
	n, err := idx.filter(query, first, reuse[:rows-first])
	if err != nil {
		return nil, err
	}
	return reuse[:n], nil
}

// FilterInto writes at most len(dst) indices and returns the total number
// of matches, which may exceed len(dst). Use nil to count only. Errors leave
// dst unchanged. Use a separate destination for each concurrent search.
func (idx *FilterIndex) FilterInto(query string, dst []uint32) (int, error) {
	return idx.FilterFromInto(query, 0, dst)
}

// FilterFromInto is FilterInto over rows [first, Len()). It writes original
// indices and counts all suffix matches, even if dst is short or nil.
// An invalid query or first outside [0, Len()] returns ErrRange without
// changing dst.
func (idx *FilterIndex) FilterFromInto(query string, first int, dst []uint32) (int, error) {
	idx.mu.RLock()
	defer idx.mu.RUnlock()
	if first < 0 || first > idx.count() || len(query) > MaxQueryBytes || !utf8.ValidString(query) {
		return 0, ErrRange
	}
	return idx.filter(query, first, dst)
}

// Both input buffers stay locked and all pointers are borrowed for one call.
func (idx *FilterIndex) filter(query string, first int, dst []uint32) (int, error) {
	rows := idx.count()
	if first == rows {
		return 0, nil
	}
	if len(dst) > rows-first {
		dst = dst[:rows-first]
	}
	n := C.tidal_filter_from((*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(idx.data))), C.uint32_t(len(idx.data)),
		(*C.uint32_t)(unsafe.Pointer(unsafe.SliceData(idx.offsets))), C.uint32_t(rows), C.uint32_t(first),
		(*C.uint8_t)(unsafe.Pointer(unsafe.StringData(query))), C.uint32_t(len(query)),
		(*C.uint32_t)(unsafe.Pointer(unsafe.SliceData(dst))), C.uint32_t(len(dst)))
	if n > C.uint32_t(rows-first) {
		return 0, ErrABI
	}
	return int(n), nil
}
