//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
#include <stddef.h>

// No Go pointer arrays cross cgo. Construct the borrowed pointers only on
// the C stack. Short rows travel by value, longer ones borrow a byte slice.
typedef struct { uint32_t key, label, compact, priority; } go_hint;
typedef struct { go_hint items[TIDAL_MAX_HINTS]; uint8_t text[256]; } go_hint_input;
typedef struct { tidal_hint_span spans[TIDAL_MAX_HINTS]; uint32_t shown; } go_hint_output;

static go_hint_output go_hints(void *ctx, tidal_rect area, go_hint_input input,
        const uint8_t *large, uint32_t count, tidal_hint_style style) {
    go_hint_output out = {0};
    tidal_hint items[TIDAL_MAX_HINTS];
    const char *p = (const char *)(large ? large : input.text);
    for (uint32_t i = 0; i < count; i++) {
        go_hint h = input.items[i];
        items[i] = (tidal_hint){p, h.key, p + h.key, h.label, NULL, 0, h.priority};
        p += h.key + h.label;
        if (h.compact != UINT32_MAX) {
            items[i].compact = p;
            items[i].compact_len = h.compact;
            p += h.compact;
        }
    }
    out.shown = tidal_hints(ctx, &area, items, count, &style, out.spans);
    return out;
}
*/
import "C"

import (
	"math"
	"unsafe"
)

// MaxHints is the maximum number of shortcuts on one row.
const MaxHints = C.TIDAL_MAX_HINTS

// Hint describes a shortcut for display. Higher priorities (0..255) fit
// first, with earlier items winning ties. Visible items keep their order.
// A nil Compact requires the full label. A pointer to "" allows just the key.
// Empty or blank keys are hidden. The caller owns all key handling.
type Hint struct {
	Key, Label string
	Compact    *string
	Priority   int
}

// HintStyle configures a shortcut row. The zero value uses DefaultTheme,
// left alignment and a two-cell gap. Gaps shrink to one cell as needed.
type HintStyle struct {
	Gap        int
	Alignment  Alignment
	Pressed    *int   // Optional zero-based input index. Only changes appearance.
	Key, Label *Style // Optional overrides. Label also fills the row.
}

// HintStyle uses the theme's foreground for bold keys and muted text for labels.
func (t Theme) HintStyle() HintStyle {
	return HintStyle{
		Key:   &Style{FG: t.FG, BG: t.BG, Attrs: Bold},
		Label: &Style{FG: t.Muted, BG: t.BG},
	}
}

// HintSpan describes one shortcut in cells relative to the start of the row.
// Width is zero for a hidden item. Compact reports use of the shorter form.
type HintSpan struct {
	X, Width int
	Compact  bool
}

// HintSpans is a snapshot with one span for each original hint.
type HintSpans []HintSpan

// Hit returns the original item index at a local column. Check the row
// separately. Alignment padding and gaps have no target.
func (spans HintSpans) Hit(column int) (index int, ok bool) {
	for i, span := range spans {
		if span.X >= 0 && column >= span.X && column-span.X < span.Width {
			return i, true
		}
	}
	return 0, false
}

// MeasureHints lays out hints without drawing. Width is 0..MaxAxis cells.
// The limits are MaxHints items and MaxText UTF-8 bytes across all strings.
func MeasureHints(width int, items []Hint, style HintStyle) (HintSpans, error) {
	if width < 0 || width > MaxAxis {
		return nil, ErrRange
	}
	return hints(nil, Rect{Width: width, Height: 1}, items, style)
}

// Hints replaces only the first row of the clipped area. It uses the same
// limits as MeasureHints. Invalid input returns ErrRange without drawing.
// Recompute spans after a resize or any change to the displayed shortcuts.
func (s *Surface) Hints(area Rect, items []Hint, style HintStyle) (HintSpans, error) {
	if !area.valid() {
		return nil, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	return hints(st.ptr, area, items, style)
}

// Hints draws a row in a local rectangle. Span columns start at area's left edge.
func (c Canvas) Hints(area Rect, items []Hint, style HintStyle) (HintSpans, error) {
	return c.surface.Hints(c.absolute(area), items, style)
}

func (style HintStyle) native(count int) (C.tidal_hint_style, error) {
	defaults := DefaultTheme().HintStyle()
	if style.Key == nil {
		style.Key = defaults.Key
	}
	if style.Label == nil {
		style.Label = defaults.Label
	}
	if style.Gap == 0 {
		style.Gap = 2
	}
	if !valid(style.Gap) || style.Alignment > AlignRight || !style.Key.valid() || !style.Label.valid() {
		return C.tidal_hint_style{}, ErrRange
	}
	var pressed int
	if style.Pressed != nil {
		i := *style.Pressed
		if i < 0 || i >= count {
			return C.tidal_hint_style{}, ErrRange
		}
		pressed = i + 1
	}
	return C.tidal_hint_style{
		gap: C.uint32_t(style.Gap), alignment: C.uint32_t(style.Alignment), pressed: C.uint32_t(pressed),
		key_fg: C.uint32_t(style.Key.FG), key_bg: C.uint32_t(style.Key.BG), key_attrs: C.uint32_t(style.Key.Attrs),
		label_fg: C.uint32_t(style.Label.FG), label_bg: C.uint32_t(style.Label.BG), label_attrs: C.uint32_t(style.Label.Attrs),
	}, nil
}

func hints(ctx *C.tidal_ctx, area Rect, items []Hint, style HintStyle) (HintSpans, error) {
	if len(items) > MaxHints {
		return nil, ErrRange
	}
	opts, err := style.native(len(items))
	if err != nil {
		return nil, err
	}

	var in C.go_hint_input
	var fields [MaxHints * 3]string
	total := 0
	for i, h := range items {
		if h.Priority < 0 || h.Priority > 255 {
			return nil, ErrRange
		}
		parts := fields[i*3 : i*3+3]
		parts[0], parts[1] = h.Key, h.Label
		if h.Compact != nil {
			parts[2] = *h.Compact
		}
		for _, part := range parts {
			if len(part) > MaxText-total {
				return nil, ErrRange
			}
			total += len(part)
		}
		meta := &in.items[i]
		meta.key, meta.label = C.uint32_t(len(h.Key)), C.uint32_t(len(h.Label))
		meta.priority = C.uint32_t(h.Priority)
		meta.compact = math.MaxUint32
		if h.Compact != nil {
			meta.compact = C.uint32_t(len(parts[2]))
		}
	}
	// Leave one byte for a non-nil pointer to a trailing empty compact label.
	var large []byte
	data := unsafe.Slice((*byte)(unsafe.Pointer(&in.text[0])), len(in.text))
	if total >= len(data) {
		large = make([]byte, total+1)
		data = large
	}
	for _, part := range fields[:len(items)*3] {
		data = data[copy(data, part):]
	}
	out := C.go_hints(unsafe.Pointer(ctx), area.native(), in, (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(large))), C.uint32_t(len(items)), opts)
	if out.shown == math.MaxUint32 {
		return nil, ErrRange
	}
	spans := make(HintSpans, len(items))
	for i := range spans {
		r := out.spans[i]
		spans[i] = HintSpan{X: int(r.x), Width: int(r.width), Compact: r.compact != 0}
	}
	return spans, nil
}
