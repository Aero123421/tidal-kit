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
	MaxQueryBytes  = 512 // UTF-8 bytes for Find, Document and FilterIndex queries.
)

// Find returns the half-open byte range of the first match in label.
// Matching uses simple Unicode 15 case folding without normalization or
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
	idx.mu.RLock()
	defer idx.mu.RUnlock()
	if len(query) > MaxQueryBytes || !utf8.ValidString(query) {
		return nil, ErrRange
	}
	rows := idx.count()
	reuse = growBounded(reuse[:0], rows, MaxFilterRows)
	n, err := idx.filter(query, reuse[:rows])
	if err != nil {
		return nil, err
	}
	return reuse[:n], nil
}

// FilterInto writes at most len(dst) indices and returns the total number
// of matches, which may exceed len(dst). Use nil to count only. Errors leave
// dst unchanged. Use a separate destination for each concurrent search.
func (idx *FilterIndex) FilterInto(query string, dst []uint32) (int, error) {
	idx.mu.RLock()
	defer idx.mu.RUnlock()
	if len(query) > MaxQueryBytes || !utf8.ValidString(query) {
		return 0, ErrRange
	}
	if len(dst) > idx.count() {
		dst = dst[:idx.count()]
	}
	return idx.filter(query, dst)
}

// Both input buffers stay locked and all pointers are borrowed for one call.
func (idx *FilterIndex) filter(query string, dst []uint32) (int, error) {
	rows := idx.count()
	if rows == 0 {
		return 0, nil
	}
	n := C.tidal_filter((*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(idx.data))), C.uint32_t(len(idx.data)),
		(*C.uint32_t)(unsafe.Pointer(unsafe.SliceData(idx.offsets))), C.uint32_t(rows),
		(*C.uint8_t)(unsafe.Pointer(unsafe.StringData(query))), C.uint32_t(len(query)),
		(*C.uint32_t)(unsafe.Pointer(unsafe.SliceData(dst))), C.uint32_t(len(dst)))
	if n > C.uint32_t(rows) {
		return 0, ErrABI
	}
	return int(n), nil
}
