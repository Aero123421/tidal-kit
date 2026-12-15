//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>

// Accept the opaque handle as void * to avoid boxing it per paste byte on Go 1.20.
static uint32_t go_picker_event(void *handle, const uint32_t words[6]) {
    return tidal_picker_event(handle, words);
}

// Keep the pointer to the Go-owned, pointer-free patches on the C stack.
static uint32_t go_picker_draw_styled(tidal_picker *picker, tidal_ctx *ctx, tidal_rect area,
        tidal_system sys, const tidal_part_patch *styles, uint32_t state) {
    sys.styles = styles;
    return tidal_picker_draw_styled(picker, ctx, &area, &sys, state);
}

// Pass only values through cgo. All placement storage stays on the stack.
typedef struct { tidal_popup popup; uint32_t ok; } go_popup_result;
static go_popup_result go_place_popup(tidal_rect bounds, tidal_rect anchor, tidal_popup_options opts) {
    go_popup_result out = {0};
    out.ok = tidal_place_popup(&bounds, &anchor, &opts, &out.popup);
    return out;
}

// Pass bounded arrays by value. Only the returned Go slice needs heap storage.
typedef struct { tidal_track_spec items[64]; } go_track_specs;
typedef struct { tidal_rect rects[64]; tidal_arrangement layout; uint32_t ok; } go_arrangement;
static go_arrangement go_arrange(tidal_rect bounds, uint32_t axis, uint32_t gap,
        go_track_specs tracks, uint32_t count) {
    go_arrangement out = {0};
    out.ok = tidal_arrange(&bounds, axis, gap, tracks.items, count, out.rects, &out.layout);
    return out;
}

typedef struct { tidal_flow_item items[64]; } go_flow_items;
typedef struct { tidal_rect rects[64]; tidal_flow_result layout; uint32_t ok; } go_flow_result;
static go_flow_result go_flow(tidal_rect bounds, uint32_t gap, uint32_t row_gap,
        uint32_t alignment, go_flow_items items, uint32_t count) {
    go_flow_result out = {0};
    out.ok = tidal_flow(&bounds, gap, row_gap, alignment, items.items, count, out.rects, &out.layout);
    return out;
}

typedef struct { tidal_tiles tiles; uint32_t ok; } go_tiles_result;
static go_tiles_result go_tiles_layout(tidal_rect area, uint32_t count, tidal_tile_options opts,
        uint32_t first, uint32_t reveal) {
    go_tiles_result out = {0};
    out.ok = tidal_tiles_layout(&area, count, &opts, first, reveal, &out.tiles);
    return out;
}
typedef struct { tidal_rect area; uint32_t ok; } go_tile_rect;
static go_tile_rect go_tiles_rect(tidal_tiles tiles, uint32_t index) {
    go_tile_rect out = {0};
    out.ok = tidal_tiles_rect(&tiles, index, &out.area);
    return out;
}
static uint32_t go_tiles_hit(tidal_tiles tiles, uint32_t x, uint32_t y) {
    return tidal_tiles_hit(&tiles, x, y);
}
static uint32_t go_tiles_step(tidal_tiles tiles, uint32_t index, uint32_t code) {
    return tidal_tiles_step(&tiles, index, code);
}

// Keep transient rectangles and themes on the C stack for form controls.
static uint32_t go_label_style(void *ctx, tidal_rect area, const char *text, uint32_t len,
        uint32_t align, uint32_t fg, uint32_t bg, uint32_t attrs) {
    return tidal_label_style(ctx, &area, text, len, align, fg, bg, attrs);
}
static uint32_t go_button_ex(void *ctx, tidal_rect area, const char *text, uint32_t len,
        uint32_t state, tidal_theme theme) {
    return tidal_button_ex(ctx, &area, text, len, state, &theme);
}
static uint32_t go_checkbox(void *ctx, tidal_rect area, const char *text, uint32_t len,
        uint32_t checked, uint32_t state, tidal_theme theme) {
    return tidal_checkbox(ctx, &area, text, len, checked, state, &theme);
}

// Borrow a C stack rectangle to keep scrolled redraws allocation free.
static uint32_t go_wrapped_text(void *ctx, tidal_rect area, const char *text, uint32_t len,
        uint32_t first, uint32_t wrap, uint32_t fg, uint32_t bg, uint32_t attrs) {
    return tidal_wrapped_text(ctx, &area, text, len, first, wrap, fg, bg, attrs);
}
*/
import "C"

import (
	"encoding/binary"
	"errors"
	"math"
	"sync"
	"unicode/utf8"
	"unsafe"
)

// Rect is a zero-based region in cells. Surface uses absolute coordinates,
// Canvas uses coordinates relative to its top left corner.
type Rect struct{ X, Y, Width, Height int }

func (r Rect) valid() bool { return valid(r.X, r.Y, r.Width, r.Height) }

func (r Rect) native() C.tidal_rect {
	return C.tidal_rect{x: C.uint32_t(r.X), y: C.uint32_t(r.Y), w: C.uint32_t(r.Width), h: C.uint32_t(r.Height)}
}

func rectFrom(r C.tidal_rect) Rect {
	return Rect{int(r.x), int(r.y), int(r.w), int(r.h)}
}

// Area returns the entire current grid, or the empty rectangle after Close.
func (s *Surface) Area() Rect {
	w, h := s.Size()
	return Rect{Width: w, Height: h}
}

// PopupSide identifies an edge of the anchor.
type PopupSide uint32

const (
	PopupBelow   PopupSide = C.TIDAL_BELOW
	PopupAbove   PopupSide = C.TIDAL_ABOVE
	PopupRightOf PopupSide = C.TIDAL_RIGHT_OF
	PopupLeftOf  PopupSide = C.TIDAL_LEFT_OF
)

// PopupAlign aligns the popup across the visible anchor. Start means
// left for vertical placement and top for horizontal placement.
type PopupAlign uint32

const (
	PopupStart  PopupAlign = C.TIDAL_ALIGN_START
	PopupCenter PopupAlign = C.TIDAL_ALIGN_CENTER
	PopupEnd    PopupAlign = C.TIDAL_ALIGN_END
)

// PopupPolicy controls the sides tried in order of preference.
type PopupPolicy uint32

const (
	PopupFlip      PopupPolicy = C.TIDAL_FLIP       // Preferred side, then opposite.
	PopupAround    PopupPolicy = C.TIDAL_AROUND     // Also try right then left, or below then above.
	PopupFixedSide PopupPolicy = C.TIDAL_FIXED_SIDE // Preferred side only.
)

// PopupOptions requests a size in cells. By default placement starts
// below the anchor with left edges aligned, no gap and PopupFlip.
type PopupOptions struct {
	Width, Height int
	Side          PopupSide
	Align         PopupAlign
	Gap           int
	Policy        PopupPolicy
}

// Popup gives the fitted area and chosen side in absolute cells.
type Popup struct {
	Area Rect
	Side PopupSide
}

// PlacePopup fits a menu or tooltip beside the visible part of anchor
// within bounds, preserving Gap. The largest visible area wins, with
// earlier sides winning ties. It returns visible=false for a hidden
// anchor, zero size or no room. Dimensions, gap and rectangle endpoints
// must be in 0..MaxAxis. Placement does not draw or change focus.
func PlacePopup(bounds, anchor Rect, opts PopupOptions) (popup Popup, visible bool, err error) {
	if !bounds.valid() || !anchor.valid() || !valid(opts.Width, opts.Height, opts.Gap) {
		return Popup{}, false, ErrRange
	}
	out := C.go_place_popup(bounds.native(), anchor.native(), C.tidal_popup_options{
		width: C.uint32_t(opts.Width), height: C.uint32_t(opts.Height), side: C.uint32_t(opts.Side),
		align: C.uint32_t(opts.Align), gap: C.uint32_t(opts.Gap), policy: C.uint32_t(opts.Policy),
	})
	if out.ok != 1 {
		return Popup{}, false, ErrRange
	}
	popup = Popup{Area: rectFrom(out.popup.area), Side: PopupSide(out.popup.side)}
	return popup, popup.Area.Width > 0 && popup.Area.Height > 0, nil
}

// TileOptions describes a grid of cards in cells. Both minimums must be
// positive. Each size, gap and cap is at most MaxAxis. A zero cap is
// unlimited. If the area is smaller than one card, the card shrinks to fit.
type TileOptions struct {
	MinWidth, MinHeight int
	GapX, GapY          int
	MaxColumns, MaxRows int
	First               int  // Preferred first item, aligned down to a row and clamped to the last page.
	Reveal              *int // Optional item to bring into view, clamped to the last item.
}

// Tiles is a read-only snapshot of a virtual grid. It stores no items and
// retains no pointers. Paint only [First(), End()). The zero value is empty.
type Tiles struct{ layout C.tidal_tiles }

// LayoutTiles fits count items into an absolute rectangle. Pass the previous
// First as a scroll anchor on resize. Reveal shifts the page just enough to
// show an item. A zero width or height disables painting and navigation.
// Rectangle endpoints must be in 0..MaxAxis. Count and First are in
// 0..2^32-1. Reveal, if present, is in 0..2^32-2.
func LayoutTiles(area Rect, count int, opts TileOptions) (Tiles, error) {
	if !area.valid() || uint64(count) > math.MaxUint32 || uint64(opts.First) > math.MaxUint32 ||
		!valid(opts.MinWidth, opts.MinHeight, opts.GapX, opts.GapY, opts.MaxColumns, opts.MaxRows) {
		return Tiles{}, ErrRange
	}
	reveal := C.uint32_t(C.TIDAL_TILE_NONE)
	if opts.Reveal != nil {
		index := *opts.Reveal
		if uint64(index) >= math.MaxUint32 {
			return Tiles{}, ErrRange
		}
		reveal = C.uint32_t(index)
	}
	out := C.go_tiles_layout(area.native(), C.uint32_t(count), C.tidal_tile_options{
		min_width: C.uint32_t(opts.MinWidth), min_height: C.uint32_t(opts.MinHeight),
		gap_x: C.uint32_t(opts.GapX), gap_y: C.uint32_t(opts.GapY),
		max_columns: C.uint32_t(opts.MaxColumns), max_rows: C.uint32_t(opts.MaxRows),
	}, C.uint32_t(opts.First), reveal)
	if out.ok != 1 {
		return Tiles{}, ErrRange
	}
	return Tiles{layout: out.tiles}, nil
}

// Area returns the absolute grid bounds.
func (t Tiles) Area() Rect { return rectFrom(t.layout.area) }

// Count returns the total item count, including items off screen.
func (t Tiles) Count() int { return int(t.layout.count) }

// First returns the first visible item index.
func (t Tiles) First() int { return int(t.layout.first) }

// End returns the exclusive end of the visible range.
func (t Tiles) End() int { return int(t.layout.end) }

// Columns returns the number of columns that fit, including empty slots.
func (t Tiles) Columns() int { return int(t.layout.columns) }

// Rows returns the number of rows that fit, including empty slots.
func (t Tiles) Rows() int { return int(t.layout.rows) }

// GapX returns the horizontal gap in cells.
func (t Tiles) GapX() int { return int(t.layout.gap_x) }

// GapY returns the vertical gap in cells.
func (t Tiles) GapY() int { return int(t.layout.gap_y) }

// Rect returns the absolute cells occupied by a visible item.
func (t Tiles) Rect(index int) (Rect, bool) {
	if index < 0 || index >= t.Count() {
		return Rect{}, false
	}
	out := C.go_tiles_rect(t.layout, C.uint32_t(index))
	return rectFrom(out.area), out.ok == 1
}

func tileIndex(id C.uint32_t) (int, bool) {
	if id == C.TIDAL_TILE_NONE {
		return 0, false
	}
	return int(id), true
}

// Hit returns the item under an absolute cell. Gutters and empty slots miss.
func (t Tiles) Hit(x, y int) (int, bool) {
	if !valid(x, y) {
		return 0, false
	}
	return tileIndex(C.go_tiles_hit(t.layout, C.uint32_t(x), C.uint32_t(y)))
}

// Step moves from any valid index, even off screen. Arrows never wrap.
// PageUp and PageDown move by the row capacity. Vertical moves preserve
// the column when possible. Home and End select the first and last item.
// It returns false when there is no change. Pass the new index as Reveal
// on the next layout to scroll it into view.
func (t Tiles) Step(index int, code KeyCode) (int, bool) {
	if index < 0 || index >= t.Count() {
		return 0, false
	}
	return tileIndex(C.go_tiles_step(t.layout, C.uint32_t(index), C.uint32_t(code)))
}

// ColorScale samples 1..256 evenly spaced RGB stops in OKLab and returns
// 1..65536 RGB colors. The first sample is the first stop. If size > 1,
// the final sample is the last stop. Build once and reuse across frames.
func ColorScale(stops []Color, size int) ([]Color, error) {
	if len(stops) == 0 || len(stops) > 256 || size < 1 || size > 65536 {
		return nil, ErrRange
	}
	for _, c := range stops {
		if c > 0xffffff {
			return nil, ErrRange
		}
	}
	out := make([]Color, size)
	if C.tidal_color_scale((*C.uint32_t)(unsafe.Pointer(&stops[0])), C.uint32_t(len(stops)),
		(*C.uint32_t)(unsafe.Pointer(&out[0])), C.uint32_t(size)) != 1 {
		return nil, ErrRange
	}
	return out, nil
}

// ContrastRatio returns the luminance contrast from 1 to 21 after color
// mapping. Indexed assumes the standard xterm palette. In Mono the terminal
// chooses the colors, so the result is (0, false, nil).
func ContrastRatio(a, b Color, mode Mode) (ratio float64, known bool, err error) {
	if (a|b) > 0xffffff || mode > Mono {
		return 0, false, ErrRange
	}
	ratio = float64(C.tidal_contrast_ratio(C.uint32_t(a), C.uint32_t(b), C.uint32_t(mode)))
	return ratio, ratio != 0, nil
}

// Ink chooses the foreground with higher contrast against bg in mode.
// It returns dark on a tie or in Mono.
func Ink(bg, dark, light Color, mode Mode) (Color, error) {
	if (bg|dark|light) > 0xffffff || mode > Mono {
		return 0, ErrRange
	}
	return Color(C.tidal_color_ink(C.uint32_t(bg), C.uint32_t(dark), C.uint32_t(light), C.uint32_t(mode))), nil
}

// Theme holds the six RGB colors used by native components.
type Theme struct{ BG, FG, Muted, Edge, Accent, Selected Color }

// ThemeFromColors builds a palette for RGB and xterm indexed output. It keeps
// bg and adjusts fg and accent as needed. FG, Accent and Muted have at least
// 4.5:1 contrast against BG and Selected. Accent has at least 3:1 against Edge.
// With highContrast, the text minimum rises to 7:1 and Edge must reach 3:1
// against BG. ErrRange means invalid RGB or no suitable palette for this bg.
// Build once when the colors change and reuse the result across frames.
func ThemeFromColors(bg, fg, accent Color, highContrast bool) (Theme, error) {
	var t C.tidal_theme
	if C.tidal_theme_from_colors(C.uint32_t(bg), C.uint32_t(fg), C.uint32_t(accent), flag(highContrast), &t) != 1 {
		return Theme{}, ErrRange
	}
	return themeFrom(t), nil
}

func themeFrom(t C.tidal_theme) Theme {
	return Theme{
		BG: Color(t.bg), FG: Color(t.fg), Muted: Color(t.muted),
		Edge: Color(t.edge), Accent: Color(t.accent), Selected: Color(t.selected),
	}
}

// DefaultTheme returns an independent copy of the standard palette.
func DefaultTheme() Theme {
	return Theme{BG: 0x0b0e18, FG: 0xf2f1fc, Muted: 0x959fbc, Edge: 0x303a55, Accent: 0x69e1e5, Selected: 0x24223d}
}

// DuskTheme matches the Dusk diff pane and diverging bar charts.
func DuskTheme() Theme {
	return Theme{BG: 0x101321, FG: 0xe5e8f4, Muted: 0x9da8ca, Edge: 0x343e59, Accent: 0xffc18f, Selected: 0x252c45}
}

// HighContrastDark returns bright text and cyan focus on black.
func HighContrastDark() Theme {
	return Theme{BG: 0x000000, FG: 0xffffff, Muted: 0xbcd6ed, Edge: 0x626e79, Accent: 0x7cfff6, Selected: 0x101528}
}

// HighContrastLight returns dark text and blue focus on white.
func HighContrastLight() Theme {
	return Theme{BG: 0xffffff, FG: 0x081420, Muted: 0x30184a, Edge: 0x72798a, Accent: 0x001756, Selected: 0xe5f0ff}
}

func (t Theme) valid() bool {
	return (t.BG | t.FG | t.Muted | t.Edge | t.Accent | t.Selected) <= 0xffffff
}

func (t Theme) native() C.tidal_theme {
	return C.tidal_theme{bg: C.uint32_t(t.BG), fg: C.uint32_t(t.FG), muted: C.uint32_t(t.Muted),
		edge: C.uint32_t(t.Edge), accent: C.uint32_t(t.Accent), selected: C.uint32_t(t.Selected)}
}

// TrackSpec describes one row or column for Arrange. The zero value requests
// a required, flexible cell. Set Min and Max equal for a fixed size.
type TrackSpec struct {
	Min      int // Minimum size in cells, up to MaxAxis. Zero means one.
	Max      int // Maximum size in cells, up to MaxAxis. Zero means unlimited.
	Weight   int // Share of extra cells, up to 65535. Zero means one.
	Priority int // Zero is required. Optional tracks use 1..255, highest first.
}

// Arrangement holds absolute positions in the original track order.
type Arrangement struct {
	Rects []Rect // One per input. Hidden tracks have a zero rectangle.
	Fits  bool   // False when nothing fits or a required minimum cannot fit.
	Shown int    // Number of visible tracks.
	Gap   int    // Actual uniform gap between visible tracks.
	Spare int    // Unassigned cells at the trailing edge.
}

// Arrange fits 1..64 tracks without a Surface. Use SplitColumns for left to
// right or SplitRows for top to bottom. Bounds endpoints and gap must be in
// 0..MaxAxis. After required minima, try optional tracks by descending priority,
// skipping those that cannot fit. Earlier ties win. Restore as much gap as
// fits, then share extra space by weight up to caps. Insufficient space yields
// Fits=false with all rectangles empty. Invalid input returns ErrRange.
func Arrange(bounds Rect, axis SplitAxis, gap int, tracks ...TrackSpec) (Arrangement, error) {
	if !bounds.valid() || !valid(gap) || len(tracks) == 0 || len(tracks) > 64 {
		return Arrangement{}, ErrRange
	}
	var in C.go_track_specs
	for i, t := range tracks {
		if !valid(t.Min, t.Max, t.Weight, t.Priority) {
			return Arrangement{}, ErrRange
		}
		in.items[i] = C.tidal_track_spec{
			min_cells: C.uint32_t(t.Min), max_cells: C.uint32_t(t.Max),
			weight: C.uint32_t(t.Weight), priority: C.uint32_t(t.Priority),
		}
	}
	out := C.go_arrange(bounds.native(), C.uint32_t(axis), C.uint32_t(gap), in, C.uint32_t(len(tracks)))
	if out.ok != 1 {
		return Arrangement{}, ErrRange
	}
	rects := make([]Rect, len(tracks))
	for i := range rects {
		rects[i] = rectFrom(out.rects[i])
	}
	return Arrangement{
		Rects: rects, Fits: out.layout.fits != 0, Shown: int(out.layout.shown),
		Gap: int(out.layout.gap), Spare: int(out.layout.spare),
	}, nil
}

// FlowItem is the measured size of one control in cells. Use Height: 1 for
// a single row. A zero width or height skips the item without adding a gap.
type FlowItem struct{ Width, Height int }

// FlowOptions controls spacing and horizontal alignment. The zero value
// packs items flush left. Use Gap: 1 for one cell between adjacent items.
type FlowOptions struct {
	Gap       int
	RowGap    int       // Preferred spacing between lines. Shrinks before clipping.
	Alignment Alignment // Align each line independently.
}

// FlowResult describes the visible part of a wrapped layout.
type FlowResult struct {
	Rects  []Rect // Absolute rectangles in input order. Hidden items have a zero rectangle.
	Height int    // Occupied height, including gaps.
	Lines  int    // Visible lines, including a clipped last line.
	Shown  int    // Visible items, including partially clipped ones.
	RowGap int    // Actual uniform gap, zero for fewer than two visible lines.
}

// Flow wraps 1..64 measured controls in order without a Surface. Items
// align to the top of each line, whose height is set by its tallest item.
// An overwide item occupies a line by itself. Empty bounds hide all items.
// Sizes, gaps and bounds endpoints must be in 0..MaxAxis. Invalid inputs
// return ErrRange.
func Flow(bounds Rect, opts FlowOptions, items ...FlowItem) (FlowResult, error) {
	if !bounds.valid() || !valid(opts.Gap, opts.RowGap) || len(items) == 0 || len(items) > 64 {
		return FlowResult{}, ErrRange
	}
	var in C.go_flow_items
	for i, item := range items {
		if !valid(item.Width, item.Height) {
			return FlowResult{}, ErrRange
		}
		in.items[i] = C.tidal_flow_item{width: C.uint32_t(item.Width), height: C.uint32_t(item.Height)}
	}
	out := C.go_flow(bounds.native(), C.uint32_t(opts.Gap), C.uint32_t(opts.RowGap),
		C.uint32_t(opts.Alignment), in, C.uint32_t(len(items)))
	if out.ok != 1 {
		return FlowResult{}, ErrRange
	}
	rects := make([]Rect, len(items))
	for i := range rects {
		rects[i] = rectFrom(out.rects[i])
	}
	return FlowResult{
		Rects: rects, Height: int(out.layout.height), Lines: int(out.layout.lines),
		Shown: int(out.layout.shown), RowGap: int(out.layout.row_gap),
	}, nil
}

// Hit returns the original item index at absolute cell (x, y).
// Hidden items, gaps and unused space below shorter controls miss.
func (r FlowResult) Hit(x, y int) (index int, ok bool) {
	for i, b := range r.Rects {
		if x >= b.X && y >= b.Y && x-b.X < b.Width && y-b.Y < b.Height {
			return i, true
		}
	}
	return 0, false
}

// Track describes a row or column. Invalid values are rejected at layout time.
type Track struct {
	kind  C.uint32_t
	value int
}

// Fixed requests a nonnegative number of cells.
func Fixed(cells int) Track { return Track{C.TIDAL_FIXED, cells} }

// Percent requests 0..100 percent of the space after gaps.
func Percent(n int) Track { return Track{C.TIDAL_PERCENT, n} }

// Flex shares the remaining space by weight (0..65535).
func Flex(weight int) Track { return Track{C.TIDAL_FLEX, weight} }

// Rows splits area top to bottom with gap cells between 1..64 tracks.
func (s *Surface) Rows(area Rect, gap int, tracks ...Track) ([]Rect, error) {
	return s.split(area, C.TIDAL_ROWS, gap, tracks)
}

// Columns splits area left to right with gap cells between 1..64 tracks.
func (s *Surface) Columns(area Rect, gap int, tracks ...Track) ([]Rect, error) {
	return s.split(area, C.TIDAL_COLUMNS, gap, tracks)
}

func (s *Surface) split(area Rect, axis C.uint32_t, gap int, tracks []Track) ([]Rect, error) {
	if !area.valid() || !valid(gap) || len(tracks) == 0 || len(tracks) > 64 {
		return nil, ErrRange
	}
	in := make([]C.tidal_track, len(tracks))
	for i, t := range tracks {
		if !valid(t.value) || (t.kind == C.TIDAL_PERCENT && t.value > 100) || (t.kind == C.TIDAL_FLEX && t.value > math.MaxUint16) {
			return nil, ErrRange
		}
		in[i] = C.tidal_track{kind: t.kind, value: C.uint32_t(t.value)}
	}
	st, err := s.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	r := area.native()
	out := make([]C.tidal_rect, len(in))
	if C.tidal_layout_split(st.ptr, &r, axis, C.uint32_t(gap), &in[0], C.uint32_t(len(in)), &out[0]) != 1 {
		return nil, ErrRange
	}
	regions := make([]Rect, len(out))
	for i, v := range out {
		regions[i] = rectFrom(v)
	}
	return regions, nil
}

// Alignment controls the horizontal placement of a label or line.
type Alignment uint32

const (
	AlignLeft   Alignment = C.TIDAL_LEFT
	AlignCenter Alignment = C.TIDAL_CENTER
	AlignRight  Alignment = C.TIDAL_RIGHT
)

func flag(value bool) C.uint32_t {
	if value {
		return 1
	}
	return 0
}

type nativeText struct {
	ctx    *C.tidal_ctx
	area   C.tidal_rect
	data   *C.char
	length C.uint32_t
	theme  C.tidal_theme
}

// withText keeps the surface locked for the duration of a synchronous call.
// The native components retain neither the string nor any Go pointers.
func (s *Surface) withText(area Rect, text string, theme Theme, paint func(nativeText) C.uint32_t) (int, error) {
	if !area.valid() || !theme.valid() || len(text) > MaxText || !utf8.ValidString(text) {
		return 0, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := paint(nativeText{
		ctx: st.ptr, area: area.native(), theme: theme.native(),
		data: (*C.char)(unsafe.Pointer(unsafe.StringData(text))), length: C.uint32_t(len(text)),
	})
	if n == math.MaxUint32 {
		return 0, ErrRange
	}
	return int(n), nil
}

func widgetResult(n int, err error) error {
	if err != nil {
		return err
	}
	if n != 1 {
		return ErrRange
	}
	return nil
}

// Label draws one aligned line within area.
func (s *Surface) Label(area Rect, text string, align Alignment, theme Theme) error {
	if !theme.valid() {
		return ErrRange
	}
	return s.LabelStyle(area, text, align, Style{FG: theme.FG, BG: theme.BG})
}

// LabelStyle aligns one line on the first row and clips it with a glyph-aware
// ellipsis. The style applies to the text and ellipsis. Other cells are unchanged.
func (s *Surface) LabelStyle(area Rect, text string, align Alignment, style Style) error {
	if align > AlignRight || !style.valid() {
		return ErrRange
	}
	return widgetResult(s.withText(area, text, Theme{}, func(v nativeText) C.uint32_t {
		return C.go_label_style(unsafe.Pointer(v.ctx), v.area, v.data, v.length, C.uint32_t(align),
			C.uint32_t(style.FG), C.uint32_t(style.BG), C.uint32_t(style.Attrs))
	}))
}

// ButtonState controls button and checkbox appearance. ButtonDisabled only
// affects drawing. Set FocusRegion.Disabled to block input as well.
type ButtonState uint32

const (
	ButtonNormal   ButtonState = C.TIDAL_BUTTON_NORMAL
	ButtonFocused  ButtonState = C.TIDAL_BUTTON_FOCUSED
	ButtonPressed  ButtonState = C.TIDAL_BUTTON_PRESSED
	ButtonDisabled ButtonState = C.TIDAL_BUTTON_DISABLED
)

// Button draws a normal or focused button.
func (s *Surface) Button(area Rect, text string, focused bool, theme Theme) error {
	state := ButtonNormal
	if focused {
		state = ButtonFocused
	}
	return s.ButtonState(area, text, state, theme)
}

// ButtonState centers text in area. Pressed buttons are underlined even in mono.
func (s *Surface) ButtonState(area Rect, text string, state ButtonState, theme Theme) error {
	if state > ButtonDisabled {
		return ErrRange
	}
	return widgetResult(s.withText(area, text, theme, func(v nativeText) C.uint32_t {
		return C.go_button_ex(unsafe.Pointer(v.ctx), v.area, v.data, v.length, C.uint32_t(state), v.theme)
	}))
}

// Checkbox paints a check mark and label on the first row. Store checked
// in the app and toggle it when FocusRouter.Confirmed returns this control's ID.
func (s *Surface) Checkbox(area Rect, text string, checked bool, state ButtonState, theme Theme) error {
	if state > ButtonDisabled {
		return ErrRange
	}
	return widgetResult(s.withText(area, text, theme, func(v nativeText) C.uint32_t {
		return C.go_checkbox(unsafe.Pointer(v.ctx), v.area, v.data, v.length, flag(checked), C.uint32_t(state), v.theme)
	}))
}

// TitledPanel paints a panel and returns its clipped content rectangle.
func (s *Surface) TitledPanel(area Rect, title string, theme Theme) (Rect, error) {
	var inside C.tidal_rect
	err := widgetResult(s.withText(area, title, theme, func(v nativeText) C.uint32_t {
		return C.tidal_panel_title(v.ctx, &v.area, v.data, v.length, &v.theme, &inside)
	}))
	return rectFrom(inside), err
}

// Paragraph wraps plain text and returns the number of rows painted.
func (s *Surface) Paragraph(area Rect, text string, theme Theme) (int, error) {
	return s.withText(area, text, theme, func(v nativeText) C.uint32_t {
		return C.tidal_paragraph(v.ctx, &v.area, v.data, v.length, &v.theme)
	})
}

// Wrap controls soft breaks in WrappedHeight, WrappedText, Document and TextArea.
type Wrap uint32

const (
	WrapWord  Wrap = C.TIDAL_WRAP_WORD  // Prefer ASCII spaces (also tabs in editors).
	WrapGlyph Wrap = C.TIDAL_WRAP_GLYPH // Break between glyphs (grapheme clusters in editors).
	WrapNone  Wrap = C.TIDAL_WRAP_NONE  // Scroll horizontally. Only valid for TextArea.
	WrapProse Wrap = C.TIDAL_WRAP_PROSE // Prefer word and East Asian breaks, keeping punctuation with its text.
)

func (w Wrap) validForText() bool {
	return w == WrapWord || w == WrapGlyph || w == WrapProse
}

// WrappedHeight counts up to maxRows wrapped rows of UTF-8 text. Use
// MaxText for the full height. Supply the clipped width in cells (0..MaxAxis).
func WrappedHeight(text string, width, maxRows int, wrap Wrap) (int, error) {
	if width < 0 || width > MaxAxis || uint64(maxRows) > math.MaxUint32 || !wrap.validForText() ||
		len(text) > MaxText || !utf8.ValidString(text) {
		return 0, ErrRange
	}
	n := C.tidal_wrapped_height((*C.char)(unsafe.Pointer(unsafe.StringData(text))), C.uint32_t(len(text)),
		C.uint32_t(width), C.uint32_t(maxRows), C.uint32_t(wrap))
	if n == C.TIDAL_RENDER_ERROR {
		return 0, ErrRange
	}
	return int(n), nil
}

// WrappedText draws up to MaxText bytes of plain UTF-8 from a zero-based
// wrapped row. It returns rows painted, including blank rows. CR, LF and
// CRLF end lines. A glyph wider than the clipped area becomes an ellipsis.
// Clear the area before replacing old text. Unused cells remain untouched.
func (s *Surface) WrappedText(area Rect, text string, firstRow int, wrap Wrap, style Style) (int, error) {
	if !area.valid() || uint64(firstRow) > math.MaxUint32 || !wrap.validForText() || !style.valid() ||
		len(text) > MaxText || !utf8.ValidString(text) {
		return 0, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	n := C.go_wrapped_text(unsafe.Pointer(st.ptr), area.native(), (*C.char)(unsafe.Pointer(unsafe.StringData(text))),
		C.uint32_t(len(text)), C.uint32_t(firstRow), C.uint32_t(wrap),
		C.uint32_t(style.FG), C.uint32_t(style.BG), C.uint32_t(style.Attrs))
	if n == C.TIDAL_RENDER_ERROR {
		return 0, ErrRange
	}
	return int(n), nil
}

// Markdown starts at a zero-based visual row and returns rows painted.
func (s *Surface) Markdown(area Rect, text string, firstRow int, theme Theme) (int, error) {
	if !valid(firstRow) {
		return 0, ErrRange
	}
	return s.withText(area, text, theme, func(v nativeText) C.uint32_t {
		return C.tidal_markdown(v.ctx, &v.area, v.data, v.length, C.uint32_t(firstRow), &v.theme)
	})
}

// ErrPickerClosed reports use of a closed or uninitialized Picker.
var ErrPickerClosed = errors.New("tidal: closed picker")

// Picker is a reusable native search list. Copies share the same lock and
// lifetime. Call Close after use. Coordinate complete frames on one goroutine.
type Picker struct{ state *pickerState }

type pickerState struct {
	mu     sync.Mutex
	ptr    *C.tidal_picker
	event  [6]C.uint32_t // Reuse under mu, including during paste.
	labels int
	multi  bool
}

// NewPicker copies 0..131072 UTF-8 labels into native memory. Embedded NUL
// is invalid. The combined limit is 16 MiB including a separator per label.
func NewPicker(labels []string) (*Picker, error) {
	return newPicker(labels, false)
}

// NewMultiPicker uses NewPicker's limits and keeps checks across filtering.
// Tab toggles the current match and advances, Shift+Tab toggles and moves
// back, and Ctrl+T toggles all matches. F2 or a click toggles one row.
// Shift+Up, Shift+Down and Shift+click extend a range. Space filters text.
// Enter confirms all checks, or the current match if nothing is checked.
// Read Checked after Handle returns PickConfirmed.
func NewMultiPicker(labels []string) (*Picker, error) {
	return newPicker(labels, true)
}

func newPicker(labels []string, multi bool) (*Picker, error) {
	if C.tidal_version() != C.TIDAL_ABI_VERSION {
		return nil, ErrABI
	}
	data, err := encodeLabels(labels, 131072, 16<<20)
	if err != nil {
		return nil, err
	}
	bytes := (*C.uint8_t)(unsafe.Pointer(unsafe.SliceData(data)))
	var ptr *C.tidal_picker
	if multi {
		ptr = C.tidal_picker_create_multi(bytes, C.uint32_t(len(data)))
	} else {
		ptr = C.tidal_picker_create(bytes, C.uint32_t(len(data)))
	}
	if ptr == nil {
		return nil, ErrMemory
	}
	return &Picker{state: &pickerState{ptr: ptr, labels: len(labels), multi: multi}}, nil
}

func (p *Picker) acquire() (*pickerState, error) {
	if p == nil || p.state == nil {
		return nil, ErrPickerClosed
	}
	st := p.state
	st.mu.Lock()
	if st.ptr == nil {
		st.mu.Unlock()
		return nil, ErrPickerClosed
	}
	return st, nil
}

// Close releases the picker once, even across copies.
func (p *Picker) Close() error {
	st, err := p.acquire()
	if err == nil {
		C.tidal_picker_destroy(st.ptr)
		st.ptr = nil
		st.mu.Unlock()
	}
	return nil
}

// Reset clears the query, selection, checks and any incomplete paste.
func (p *Picker) Reset() error {
	st, err := p.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	C.tidal_picker_reset(st.ptr)
	return nil
}

// Count returns the number of search matches, or the number of rows when
// review opened. In review, unchecking a row leaves it in place for undo.
func (p *Picker) Count() (int, error) {
	st, err := p.acquire()
	if err != nil {
		return 0, err
	}
	defer st.mu.Unlock()
	return int(C.tidal_picker_count(st.ptr)), nil
}

// Selected reports a zero-based preview index in the original slice. If there
// are no matches, ok is false. Use Confirmation to check what Enter would do.
func (p *Picker) Selected() (index int, ok bool, err error) {
	st, err := p.acquire()
	if err != nil {
		return 0, false, err
	}
	defer st.mu.Unlock()
	n := C.tidal_picker_selected(st.ptr)
	if n == 0 {
		return 0, false, nil
	}
	if n > C.uint32_t(st.labels) {
		return 0, false, ErrABI
	}
	return int(n) - 1, true, nil
}

// PickConfirmation describes plain Enter on an embedded picker right now.
type PickConfirmation uint32

const (
	ConfirmInvalid      PickConfirmation = C.TIDAL_CONFIRM_INVALID       // No valid result.
	ConfirmCurrent      PickConfirmation = C.TIDAL_CONFIRM_CURRENT       // Accept the highlighted row, checking it in a multi picker.
	ConfirmChecked      PickConfirmation = C.TIDAL_CONFIRM_CHECKED       // Accept all checks, including filtered-out rows.
	ConfirmPendingPaste PickConfirmation = C.TIDAL_CONFIRM_PENDING_PASTE // Wait for the paste to finish.
	ConfirmRejected     PickConfirmation = C.TIDAL_CONFIRM_REJECTED      // Input was rejected. Edit, move or reset.
	ConfirmTooSmall     PickConfirmation = C.TIDAL_CONFIRM_TOO_SMALL     // Give the picker more space.
	ConfirmStale        PickConfirmation = C.TIDAL_CONFIRM_STALE         // Redraw the changed preview or result list.
	ConfirmNoMatches    PickConfirmation = C.TIDAL_CONFIRM_NO_MATCHES    // No matching row or checked set.
	ConfirmUnreadable   PickConfirmation = C.TIDAL_CONFIRM_UNREADABLE    // The highlighted label cannot fit.
)

// CanConfirm reports whether this result permits confirmation.
func (c PickConfirmation) CanConfirm() bool {
	return c == ConfirmCurrent || c == ConfirmChecked
}

// Confirmation checks plain Enter without sending a key, changing checks or
// consuming a pending paste. The app still controls focus, disabled state and
// validation. Forward the actual key to Handle and use its result to commit.
func (p *Picker) Confirmation() (PickConfirmation, error) {
	st, err := p.acquire()
	if err != nil {
		return ConfirmInvalid, err
	}
	defer st.mu.Unlock()
	result := PickConfirmation(C.tidal_picker_confirmation(st.ptr))
	if result < ConfirmCurrent || result > ConfirmUnreadable {
		return ConfirmInvalid, ErrABI
	}
	return result, nil
}

// CanConfirm checks whether plain Enter would accept the current row or
// the checked set. Use Confirmation for the reason when blocked.
func (p *Picker) CanConfirm() (bool, error) {
	result, err := p.Confirmation()
	return result.CanConfirm(), err
}

// Checked returns a snapshot of all checked zero-based indices in original
// input order, including hidden matches. It returns ErrRange on a single picker.
func (p *Picker) Checked() ([]uint32, error) {
	st, err := p.acquire()
	if err != nil {
		return nil, err
	}
	defer st.mu.Unlock()
	n := C.tidal_picker_checked(st.ptr, nil, 0)
	if n == math.MaxUint32 {
		return nil, ErrRange
	}
	if n > C.uint32_t(st.labels) {
		return nil, ErrABI
	}
	if n == 0 {
		return nil, nil
	}
	out := make([]uint32, n)
	if C.tidal_picker_checked(st.ptr, (*C.uint32_t)(unsafe.Pointer(&out[0])), n) != n {
		return nil, ErrABI
	}
	return pickerIndices(out, st.labels)
}

func pickerIndices(out []uint32, labels int) ([]uint32, error) {
	for i, index := range out {
		if index >= uint32(labels) || (i > 0 && index <= out[i-1]) {
			return nil, ErrABI
		}
	}
	return out, nil
}

// IsChecked reports whether an original label is checked in a multi picker.
// A single picker or an invalid zero-based index returns ErrRange.
func (p *Picker) IsChecked(index int) (bool, error) {
	st, err := p.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if index < 0 || index >= st.labels {
		return false, ErrRange
	}
	v := C.tidal_picker_is_checked(st.ptr, C.uint32_t(index))
	if v > 1 {
		return false, ErrRange
	}
	return v == 1, nil
}

// SetReviewEnabled lets F3 review all checked rows in input order, including
// hidden matches. Off by default, so the host can use F3. F2 removes or restores
// a check. Esc, F3 or disabling review returns to search and keeps the edits.
// Redraw after switching views. Until then Enter and clicks are ignored.
// A single picker returns ErrRange.
func (p *Picker) SetReviewEnabled(enabled bool) error {
	st, err := p.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if C.tidal_picker_set_review_enabled(st.ptr, flag(enabled)) != 1 {
		return ErrRange
	}
	return nil
}

// Reviewing reports whether the checked rows are open. Route Esc here before
// closing the host. A single picker returns ErrRange.
func (p *Picker) Reviewing() (bool, error) {
	st, err := p.acquire()
	if err != nil {
		return false, err
	}
	defer st.mu.Unlock()
	if !st.multi {
		return false, ErrRange
	}
	return C.tidal_picker_reviewing(st.ptr) == 1, nil
}

// SetChecked sets or clears a check by original zero-based index, even if
// filtered out. A change returns to search. Repeating the same setting leaves
// the view unchanged. A single picker or an invalid index returns ErrRange.
func (p *Picker) SetChecked(index int, checked bool) error {
	st, err := p.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if index < 0 || index >= st.labels || C.tidal_picker_set_checked(st.ptr, C.uint32_t(index), flag(checked)) != 1 {
		return ErrRange
	}
	return nil
}

// Query returns a Go-owned copy of the current UTF-8 filter.
func (p *Picker) Query() (string, error) {
	st, err := p.acquire()
	if err != nil {
		return "", err
	}
	defer st.mu.Unlock()
	var buf [1024]byte
	n := C.tidal_picker_query(st.ptr, (*C.uint8_t)(unsafe.Pointer(&buf[0])), C.uint32_t(len(buf)))
	if n > C.uint32_t(len(buf)) || !utf8.Valid(buf[:n]) {
		return "", ErrABI
	}
	return string(buf[:n]), nil
}

// PickKind describes how a picker reacted to one event.
type PickKind uint32

const (
	PickIgnored   PickKind = C.TIDAL_PICK_IGNORED
	PickChanged   PickKind = C.TIDAL_PICK_CHANGED
	PickCancelled PickKind = C.TIDAL_PICK_CANCELLED
	PickRejected  PickKind = C.TIDAL_PICK_REJECTED
	PickChosen    PickKind = C.TIDAL_PICK_CHOSEN
	PickConfirmed PickKind = C.TIDAL_PICK_CONFIRMED
)

// PickResult.Index is the original label index when Kind is PickChosen.
// For PickConfirmed, read the multi picker's Checked indices instead.
type PickResult struct {
	Kind  PickKind
	Index int
}

func encodeEvent(e Event) ([6]C.uint32_t, error) {
	var raw [6]C.uint32_t
	words := [6]uint32{uint32(e.Kind), 0, 0, uint32(e.Mods)}
	if e.Mods&^(Ctrl|Alt|Shift) != 0 {
		return raw, ErrRange
	}
	switch e.Kind {
	case Key:
		if e.Code > F12 || !utf8.ValidRune(e.Rune) {
			return raw, ErrRange
		}
		words[1], words[2] = uint32(e.Code), uint32(e.Rune)
	case Mouse:
		if e.Button > WheelRight || e.Action > Move || !valid(e.X, e.Y) {
			return raw, ErrRange
		}
		words[1], words[2], words[4], words[5] = uint32(e.Button), uint32(e.Action), uint32(e.X), uint32(e.Y)
	case Focus:
		if e.Focused {
			words[2] = 1
		}
	case PasteByte:
		words[2] = uint32(e.Byte)
	case PasteBegin, PasteEnd:
	default:
		return raw, ErrRange
	}
	data := (*[24]byte)(unsafe.Pointer(&raw))
	for i, v := range words {
		binary.LittleEndian.PutUint32(data[4*i:], v)
	}
	return raw, nil
}

// Handle applies one decoded event. PickRejected means invalid or excessive
// user input. An invalid Event value returns ErrRange instead.
func (p *Picker) Handle(e Event) (PickResult, error) {
	raw, err := encodeEvent(e)
	if err != nil {
		return PickResult{}, err
	}
	st, err := p.acquire()
	if err != nil {
		return PickResult{}, err
	}
	defer st.mu.Unlock()
	st.event = raw
	n := C.go_picker_event(unsafe.Pointer(st.ptr), &st.event[0])
	if n == math.MaxUint32 {
		return PickResult{}, ErrRange
	}
	if n < C.TIDAL_PICK_CHOSEN || n == C.TIDAL_PICK_CONFIRMED {
		return PickResult{Kind: PickKind(n)}, nil
	}
	index := n - C.TIDAL_PICK_CHOSEN
	if index >= C.uint32_t(st.labels) {
		return PickResult{}, ErrABI
	}
	return PickResult{Kind: PickChosen, Index: int(index)}, nil
}

// Draw paints the picker and updates its hit region for subsequent mouse
// events. The caller decides which events reach an unfocused picker.
func (p *Picker) Draw(s *Surface, area Rect, focused bool, theme Theme) error {
	if !area.valid() || !theme.valid() {
		return ErrRange
	}
	return p.paint(s, func(picker *C.tidal_picker, ctx *C.tidal_ctx) C.uint32_t {
		r, t := area.native(), theme.native()
		return C.tidal_picker_draw(picker, ctx, &r, flag(focused), &t)
	})
}

// DrawStyled paints a single or multiple picker with a DesignSystem and
// updates the absolute mouse hit area. The zero system selects Harbor.
// Use zero, StateFocused or StateDisabled. Disabled wins over focus and
// only affects drawing. Stop forwarding events to a disabled picker.
// Both area ends must be at most MaxAxis. Invalid input returns ErrRange.
func (p *Picker) DrawStyled(s *Surface, area Rect, state DesignState, system DesignSystem) error {
	if !area.valid() {
		return ErrRange
	}
	sys, patches, err := system.native()
	if err != nil {
		return err
	}
	return p.paint(s, func(picker *C.tidal_picker, ctx *C.tidal_ctx) C.uint32_t {
		return C.go_picker_draw_styled(picker, ctx, area.native(), sys, patches, C.uint32_t(state))
	})
}

func (p *Picker) paint(s *Surface, draw func(*C.tidal_picker, *C.tidal_ctx) C.uint32_t) error {
	// Always acquire picker first, surface second. Neither lock crosses a
	// caller-supplied callback.
	ps, err := p.acquire()
	if err != nil {
		return err
	}
	defer ps.mu.Unlock()
	st, err := s.acquire()
	if err != nil {
		return err
	}
	defer st.mu.Unlock()
	if draw(ps.ptr, st.ptr) != 1 {
		return ErrRange
	}
	return nil
}

// Bar holds unsigned magnitudes above and below a common axis.
// A fully muted group carries an x on the axis.
type Bar struct {
	Up, Down uint32
	Muted    bool
}

// BarOptions defaults to linear scaling with color and no selection.
type BarOptions struct {
	Selected    *int // optional zero-based source index, read only during the call
	Logarithmic bool // scale both directions by log2(1 + value)
	Monochrome  bool // use explicit directional glyphs for colorless terminals
}

// Plot stores clipped geometry by value. Draw again after resizing.
type Plot struct {
	Area           Rect
	Count, Columns int
	Axis           int // absolute row of the axis when Columns is nonzero
}

func (p Plot) native() (C.tidal_plot, bool) {
	if !p.Area.valid() || !valid(p.Count, p.Columns, p.Axis) {
		return C.tidal_plot{}, false
	}
	return C.tidal_plot{area: p.Area.native(), count: C.uint32_t(p.Count), columns: C.uint32_t(p.Columns), axis: C.uint32_t(p.Axis)}, true
}

// At returns the half-open source range [first, end) under absolute,
// zero-based grid coordinates.
func (p Plot) At(x, y int) (first, end int, ok bool) {
	plot, validPlot := p.native()
	var hit C.tidal_bar_range
	if !validPlot || !valid(x, y) || C.tidal_plot_at(&plot, C.uint32_t(x), C.uint32_t(y), &hit) != 1 {
		return 0, 0, false
	}
	return int(hit.first), int(hit.end), true
}

// Band returns the full hit target of a zero-based item, including the gap.
func (p Plot) Band(index int) (Rect, bool) {
	plot, ok := p.native()
	var area C.tidal_rect
	if !ok || !valid(index) || C.tidal_plot_band(&plot, C.uint32_t(index), &area) != 1 {
		return Rect{}, false
	}
	return rectFrom(area), true
}

// DivergingBars draws up to 131072 paired magnitudes in Dusk colors. Adjacent
// samples are grouped when the clipped area has too few columns.
func (s *Surface) DivergingBars(area Rect, bars []Bar, options BarOptions) (Plot, error) {
	if !area.valid() || len(bars) > 131072 {
		return Plot{}, ErrRange
	}
	opts := C.tidal_bar_options{logarithmic: flag(options.Logarithmic), monochrome: flag(options.Monochrome)}
	if options.Selected != nil {
		i := *options.Selected
		if i < 0 || i >= len(bars) {
			return Plot{}, ErrRange
		}
		opts.selected = C.uint32_t(i + 1)
	}
	st, err := s.acquire()
	if err != nil {
		return Plot{}, err
	}
	defer st.mu.Unlock()
	data := make([]C.tidal_bar, len(bars))
	for i, b := range bars {
		data[i] = C.tidal_bar{up: C.uint32_t(b.Up), down: C.uint32_t(b.Down), muted: C.uint8_t(flag(b.Muted))}
	}
	r := area.native()
	var out C.tidal_plot
	if C.tidal_diverging_bars(st.ptr, &r, unsafe.SliceData(data), C.uint32_t(len(data)), &opts, &out) != 1 {
		return Plot{}, ErrRange
	}
	return Plot{Area: rectFrom(out.area), Count: int(out.count), Columns: int(out.columns), Axis: int(out.axis)}, nil
}
