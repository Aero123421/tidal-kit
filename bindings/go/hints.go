//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#cgo tidal_pixels CFLAGS: -DGO_TIDAL_PIXELS
#include <tidal.h>
#ifdef GO_TIDAL_PIXELS
#include <tidal_pixels.h>
#include <string.h>
#endif
#include <stddef.h>

// No Go pointer arrays cross cgo. Construct the borrowed pointers only on
// the C stack. Short rows travel by value, longer ones borrow a byte slice.
typedef struct { uint32_t key, label, compact, priority; } go_hint;
typedef struct { go_hint items[TIDAL_MAX_HINTS]; uint8_t text[256]; } go_hint_input;
typedef struct { tidal_hint_span spans[TIDAL_MAX_HINTS]; uint32_t shown; } go_hint_output;

static const char *go_unpack_hints(tidal_hint *items, const go_hint_input *input,
        const uint8_t *large, uint32_t count) {
    const char *p = (const char *)(large ? large : input->text);
    for (uint32_t i = 0; i < count; i++) {
        go_hint h = input->items[i];
        items[i] = (tidal_hint){p, h.key, p + h.key, h.label, NULL, 0, h.priority};
        p += h.key + h.label;
        if (h.compact != UINT32_MAX) {
            items[i].compact = p;
            items[i].compact_len = h.compact;
            p += h.compact;
        }
    }
    return p;
}

static go_hint_output go_hints(void *ctx, tidal_rect area, go_hint_input input,
        const uint8_t *large, uint32_t count, tidal_hint_style style) {
    go_hint_output out = {0};
    tidal_hint items[TIDAL_MAX_HINTS];
    go_unpack_hints(items, &input, large, count);
    out.shown = tidal_hints(ctx, &area, items, count, &style, out.spans);
    return out;
}

static uint32_t go_hint_guide(tidal_ctx *ctx, tidal_rect area, go_hint_input input,
        const uint8_t *large, uint32_t count, tidal_hint_guide_options opts,
        tidal_system system, const tidal_part_patch *styles, tidal_hint_guide_layout *out) {
    tidal_hint items[TIDAL_MAX_HINTS];
    go_unpack_hints(items, &input, large, count);
    system.styles = styles;
    return tidal_hint_guide(ctx, &area, &system, items, count, &opts, out);
}

typedef struct {
    tidal_hint_bar_layout layout;
    tidal_hint_placement slots[TIDAL_MAX_HINTS];
    tidal_rect clip;
    uint32_t shown, use_cells, pixel_w, pixel_h;
} go_hint_bar_output;

#ifdef GO_TIDAL_PIXELS
// Upgrade the occupied rows only. Keep the same borrowed inputs for both
// renders, and report any successful resize even if glyphs are missing.
static void go_present_hint_bar(tidal_ctx *ctx, tidal_pixels_ctx *pixels, tidal_rect area,
        const tidal_hint *items, uint32_t count, const tidal_hint_bar_options *opts,
        const tidal_theme *theme, go_hint_bar_output *out) {
    tidal_overlay_metrics m;
    area.h = out->layout.frame.h;
    if (!tidal_overlay_size(ctx, &area, &m) || !tidal_pixels_resize(pixels, m.width, m.height)) return;
    out->pixel_w = m.width;
    out->pixel_h = m.height;

    tidal_rect image = {0, 0, m.width, m.height};
    tidal_hint_bar_layout layout = {0};
    tidal_hint_placement slots[TIDAL_MAX_HINTS] = {0};
    uint32_t shown = tidal_pixels_hint_bar(pixels, &image, m.cell_w, m.cell_h, items, count,
        opts, theme, slots, &layout, NULL);
    // The shared ABI records consist entirely of uint32_t fields.
    if (shown != out->shown || memcmp(&layout, &out->layout, sizeof(layout)) ||
        memcmp(slots, out->slots, count * sizeof(slots[0]))) return;
    tidal_overlay_rgb(ctx, &area, tidal_pixels_data(pixels), 3 * m.width * m.height, m.width, m.height, out->layout.background);
}
#endif

typedef struct { uint32_t items[TIDAL_MAX_HINTS]; } go_hint_widths;
static go_hint_bar_output go_hint_bar(void *ctx, tidal_rect area, go_hint_input input,
        const uint8_t *large, uint32_t count, tidal_hint_bar_options opts,
        uint32_t has_separator, go_hint_widths widths, tidal_theme theme,
        uint32_t cell_w, uint32_t cell_h, void *overlay) {
    go_hint_bar_output out = {0};
    tidal_hint items[TIDAL_MAX_HINTS];
    const char *end = go_unpack_hints(items, &input, large, count);
    if (has_separator) opts.separator = end;
    if (opts.reserve_len) opts.reserve = widths.items;
#ifdef GO_TIDAL_PIXELS
    if (cell_w) {
        out.shown = tidal_pixels_hint_bar(ctx, &area, cell_w, cell_h, items, count,
            &opts, &theme, out.slots, &out.layout, &out.clip);
        out.use_cells = out.shown == TIDAL_PIXELS_USE_CELLS;
        return out;
    }
#endif
    out.shown = tidal_hint_bar(ctx, &area, items, count, &opts, &theme, out.slots, &out.layout);
#ifdef GO_TIDAL_PIXELS
    if (overlay && out.shown && out.shown != UINT32_MAX)
        go_present_hint_bar(ctx, overlay, area, items, count, &opts, &theme, &out);
#endif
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
	large, err := packHints(&in, items, "")
	if err != nil {
		return nil, err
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

// Callers check the item count before indexing the fixed arrays.
func packHints(in *C.go_hint_input, items []Hint, separator string) ([]byte, error) {
	if len(separator) > MaxText {
		return nil, ErrRange
	}
	var fields [MaxHints * 3]string
	total := len(separator)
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
	// Leave one byte for a non-nil pointer to a trailing empty compact label or separator.
	var large []byte
	data := unsafe.Slice((*byte)(unsafe.Pointer(&in.text[0])), len(in.text))
	if total >= len(data) {
		large = make([]byte, total+1)
		data = large
	}
	for _, part := range fields[:len(items)*3] {
		data = data[copy(data, part):]
	}
	copy(data, separator)
	return large, nil
}

func hintBar(ctx *C.tidal_ctx, area Rect, items []Hint, options HintBarOptions) (HintBarLayout, error) {
	result, err := renderHintBar(unsafe.Pointer(ctx), nil, area, 0, 0, items, options)
	return result.cells, err
}

type hintBarResult struct {
	cells                   HintBarLayout
	clip                    Rect
	useCells                bool
	pixelWidth, pixelHeight int
}

// A zero cell width selects the terminal renderer or measurement. PixelSurface
// requires positive dimensions before passing its own native handle here.
func renderHintBar(ctx, overlay unsafe.Pointer, area Rect, cellWidth, cellHeight int, items []Hint, options HintBarOptions) (hintBarResult, error) {
	if len(items) > MaxHints || len(options.Reserve) > len(items) {
		return hintBarResult{}, ErrRange
	}
	opts, err := options.native(len(items))
	if err != nil {
		return hintBarResult{}, err
	}
	theme := DefaultTheme()
	if options.Theme != nil {
		theme = *options.Theme
	}
	var separator string
	if options.Separator != nil {
		separator = *options.Separator
	}
	var in C.go_hint_input
	large, err := packHints(&in, items, separator)
	if err != nil {
		return hintBarResult{}, err
	}
	opts.separator_len = C.uint32_t(len(separator))
	var widths C.go_hint_widths
	for i, w := range options.Reserve {
		if w < 0 || w > MaxAxis {
			return hintBarResult{}, ErrRange
		}
		widths.items[i] = C.uint32_t(w)
	}
	opts.reserve_len = C.uint32_t(len(options.Reserve))
	out := C.go_hint_bar(ctx, area.native(), in,
		(*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(large))), C.uint32_t(len(items)),
		opts, flag(options.Separator != nil), widths, theme.native(), C.uint32_t(cellWidth), C.uint32_t(cellHeight), overlay)
	if out.shown == math.MaxUint32 {
		return hintBarResult{}, ErrRange
	}
	if out.use_cells != 0 {
		return hintBarResult{useCells: true}, nil
	}
	slots := make([]HintPlacement, len(items))
	for i := range slots {
		p := out.slots[i]
		slots[i] = HintPlacement{
			Bounds: rectFrom(p.bounds), Cap: rectFrom(p.cap), Key: rectFrom(p.key),
			Label: rectFrom(p.label), Separator: rectFrom(p.separator),
			Compact: p.compact != 0, Disabled: p.disabled != 0,
		}
	}
	l := out.layout
	cells := HintBarLayout{
		Frame: rectFrom(l.frame), Variant: HintVariant(l.variant), Background: Color(l.background),
		Gap: int(l.gap), Padding: int(l.padding), Shown: int(out.shown), Slots: slots,
	}
	return hintBarResult{
		cells: cells, clip: rectFrom(out.clip),
		pixelWidth: int(out.pixel_w), pixelHeight: int(out.pixel_h),
	}, nil
}

func hintGuide(ctx *C.tidal_ctx, area Rect, items []Hint, options HintGuideOptions) (HintGuideLayout, error) {
	if len(items) > MaxHints || uint64(options.First.Item) > math.MaxUint32 || uint64(options.First.Line) > math.MaxUint32 ||
		options.Gap < 0 || options.Gap > MaxAxis || options.MinLabel < 0 || options.MinLabel > MaxAxis {
		return HintGuideLayout{}, ErrRange
	}
	mask, err := hintDisabledMask(options.Disabled, len(items))
	if err != nil {
		return HintGuideLayout{}, err
	}
	opts := C.tidal_hint_guide_options{
		first: C.tidal_guide_position{item: C.uint32_t(options.First.Item), line: C.uint32_t(options.First.Line)},
		gap:   C.uint32_t(options.Gap), min_label: C.uint32_t(options.MinLabel),
		disabled_lo: C.uint32_t(mask), disabled_hi: C.uint32_t(mask >> 32),
	}
	sys, patches, err := options.System.native()
	if err != nil {
		return HintGuideLayout{}, err
	}
	var in C.go_hint_input
	large, err := packHints(&in, items, "")
	if err != nil {
		return HintGuideLayout{}, err
	}
	var l C.tidal_hint_guide_layout
	if C.go_hint_guide(ctx, area.native(), in, (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(large))),
		C.uint32_t(len(items)), opts, sys, patches, &l) != 1 {
		return HintGuideLayout{}, ErrRange
	}
	pos := func(p C.tidal_guide_position) GuidePosition {
		return GuidePosition{Item: int(p.item), Line: int(p.line)}
	}
	return HintGuideLayout{
		First: pos(l.first), Previous: pos(l.previous), Next: pos(l.next),
		PageUp: pos(l.page_up), PageDown: pos(l.page_down), Last: pos(l.last),
		End: int(l.end), Count: int(l.count), Rows: int(l.rows), TotalRows: int(l.total_rows), LabelX: int(l.label_x),
	}, nil
}
