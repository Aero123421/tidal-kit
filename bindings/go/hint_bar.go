//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

// HintVariant selects the presentation of a shortcut bar.
type HintVariant uint32

const (
	HintMinimal   HintVariant = C.TIDAL_HINT_MINIMAL
	HintKeycaps   HintVariant = C.TIDAL_HINT_KEYCAPS
	HintSegmented HintVariant = C.TIDAL_HINT_SEGMENTED
	HintFloating  HintVariant = C.TIDAL_HINT_FLOATING
	HintToolbar   HintVariant = C.TIDAL_HINT_TOOLBAR
)

// HintBarOptions configures a responsive shortcut bar. The zero value gives
// one minimal row, aligned left, with DefaultTheme. Indexed fields refer to
// the original zero-based input order. State changes preserve geometry.
type HintBarOptions struct {
	Variant                             HintVariant
	Alignment                           Alignment
	Gap                                 int     // Preferred cell gap, 0 for two.
	KeepGap                             bool    // Keep at least Gap cells between items on the same row, even if fewer fit.
	Padding                             *int    // Cells per side. Keycaps also pad the key before a label. Nil for automatic.
	Wrap                                bool    // Allow extra rows within the available height.
	Separator                           *string // Nil uses the variant default. An empty string suppresses it.
	Primary                             *int    // Accent this key and label without selecting the item.
	Trailing                            *int    // Align this item and later ones right, earlier items left. Overrides Alignment.
	Reserve                             []int   // Preferred content widths in cells before padding. Spare columns stay inert.
	Hovered, Selected, Focused, Pressed *int
	Disabled                            []int // Items that remain visible when they fit but never receive hits.
	Theme                               *Theme
	Key, Label, Surface, Divider        *Style // Optional base styles before state changes.
}

// HintPlacement describes one item in cells relative to the bar area.
// Bounds covers the target and has zero width when hidden. Cap covers
// the key with any keycap padding. Key and Label cover text only.
// Separator precedes the item.
type HintPlacement struct {
	Bounds, Cap, Key, Label, Separator Rect
	Compact, Disabled                  bool
}

// HintBarLayout records the actual variant, spacing and occupied frame
// including any border. Slots retains one placement per input in order.
type HintBarLayout struct {
	Frame               Rect
	Variant             HintVariant
	Gap, Padding, Shown int
	Background          Color // Resolved surface background, including reverse video.
	Slots               []HintPlacement
}

// Hit returns the original index at local cell (x,y). Hidden and disabled
// items, gaps, separators and the frame border have no target.
func (l HintBarLayout) Hit(x, y int) (index int, ok bool) {
	for i, p := range l.Slots {
		b := p.Bounds
		if !p.Disabled && x >= b.X && y >= b.Y && x-b.X < b.Width && y-b.Y < b.Height {
			return i, true
		}
	}
	return 0, false
}

// MeasureHintBar lays out up to MaxHints hints without drawing. Dimensions,
// gap and padding must be in 0..MaxAxis. The MaxText UTF-8 byte budget
// includes all labels, keys, compact alternatives and the separator.
func MeasureHintBar(width, height int, items []Hint, options HintBarOptions) (HintBarLayout, error) {
	if width < 0 || height < 0 || width > MaxAxis || height > MaxAxis {
		return HintBarLayout{}, ErrRange
	}
	return hintBar(nil, Rect{Width: width, Height: height}, items, options)
}

// HintBar draws a shortcut bar, clearing the full clipped width of its
// occupied rows. Returned rectangles start at area's origin. Invalid inputs
// return ErrRange without drawing. Recompute after resize or content changes.
func (s *Surface) HintBar(area Rect, items []Hint, options HintBarOptions) (HintBarLayout, error) {
	if !area.valid() {
		return HintBarLayout{}, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return HintBarLayout{}, err
	}
	defer st.mu.Unlock()
	return hintBar(st.ptr, area, items, options)
}

// HintBar draws in a local rectangle. Hit coordinates are relative to area.
func (c Canvas) HintBar(area Rect, items []Hint, options HintBarOptions) (HintBarLayout, error) {
	return c.surface.HintBar(c.absolute(area), items, options)
}

func (o HintBarOptions) native(count int) (C.tidal_hint_bar_options, error) {
	var opts C.tidal_hint_bar_options
	if o.Variant > HintToolbar || o.Alignment > AlignRight || o.Gap < 0 || o.Gap > MaxAxis {
		return opts, ErrRange
	}
	opts.variant, opts.alignment, opts.gap, opts.wrap = C.uint32_t(o.Variant), C.uint32_t(o.Alignment), C.uint32_t(o.Gap), flag(o.Wrap)
	if o.KeepGap {
		opts.overrides |= C.TIDAL_HINT_KEEP_GAP
	}
	if o.Padding != nil {
		if *o.Padding < 0 || *o.Padding > MaxAxis {
			return opts, ErrRange
		}
		opts.padding = C.uint32_t(*o.Padding + 1)
	}
	for _, field := range [...]struct {
		index *int
		dst   *C.uint32_t
	}{
		{o.Primary, &opts.primary},
		{o.Trailing, &opts.trailing},
		{o.Hovered, &opts.hovered},
		{o.Selected, &opts.selected},
		{o.Focused, &opts.focused},
		{o.Pressed, &opts.pressed},
	} {
		if field.index == nil {
			continue
		}
		i := *field.index
		if i < 0 || i >= count {
			return opts, ErrRange
		}
		*field.dst = C.uint32_t(i + 1)
	}
	mask, err := hintDisabledMask(o.Disabled, count)
	if err != nil {
		return opts, err
	}
	opts.disabled_lo, opts.disabled_hi = C.uint32_t(mask), C.uint32_t(mask>>32)
	for _, field := range [...]struct {
		style *Style
		dst   *C.tidal_style
		bit   C.uint32_t
	}{
		{o.Key, &opts.key, C.TIDAL_HINT_KEY},
		{o.Label, &opts.label, C.TIDAL_HINT_LABEL},
		{o.Surface, &opts.surface, C.TIDAL_HINT_SURFACE},
		{o.Divider, &opts.divider, C.TIDAL_HINT_DIVIDER},
	} {
		if field.style == nil {
			continue
		}
		s := *field.style
		if !s.valid() {
			return opts, ErrRange
		}
		opts.overrides |= field.bit
		*field.dst = C.tidal_style{fg: C.uint32_t(s.FG), bg: C.uint32_t(s.BG), attrs: C.uint32_t(s.Attrs)}
	}
	return opts, nil
}

func hintDisabledMask(disabled []int, count int) (uint64, error) {
	var mask uint64
	for _, i := range disabled {
		if i < 0 || i >= count {
			return 0, ErrRange
		}
		mask |= 1 << i
	}
	return mask, nil
}
