//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

/*
#include <tidal.h>
*/
import "C"

import (
	"unicode/utf8"
	"unsafe"
)

// HintBarTarget is a *Surface or Canvas for drawing a shortcut bar.
type HintBarTarget interface {
	HintBar(Rect, []Hint, HintBarOptions) (HintBarLayout, error)
	hintBarTarget(Rect) (*Surface, Rect)
}

func (s *Surface) hintBarTarget(area Rect) (*Surface, Rect) { return s, area }
func (c Canvas) hintBarTarget(area Rect) (*Surface, Rect)   { return &c.surface, c.absolute(area) }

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

// Chord identifies one decoded key. Set Rune only for Char. Case and
// modifier bits are independent: 'Y' does not imply Shift.
type Chord struct {
	Code KeyCode
	Rune rune
	Mods Modifiers
}

// Caption returns the default hint key, such as "Ctrl+s", "Esc" or "↑".
// Invalid chords return ErrRange even when a custom caption is supplied.
func (k Chord) Caption() (string, error) {
	var buf [24]C.char
	n := C.tidal_key_caption(C.uint32_t(k.Code), C.uint32_t(k.Rune), C.uint32_t(k.Mods), &buf[0], C.uint32_t(len(buf)))
	if n == 0 || n > C.uint32_t(len(buf)) {
		return "", ErrRange
	}
	return C.GoStringN(&buf[0], C.int(n)), nil
}

// Shortcut binds a key to an application ID. Multiple keys may share an ID.
// For a display-only reminder, set Reminder and Caption and omit ID and Key.
type Shortcut[ID comparable] struct {
	ID           ID
	Key          Chord
	Caption      string // Overrides Key.Caption for display only.
	Label        string
	Compact      *string // Nil requires the full label. Point to an empty string for the key alone.
	Priority     int
	Disabled     bool // Visible when space permits, but never dispatches.
	KeyboardOnly bool // Ignore pointer activation even when the hint is visible.
	Reminder     bool
}

type shortcutTarget[ID comparable] struct {
	id               ID
	key              Chord
	enabled, pointer bool
}

// Shortcuts is an immutable table for one active scope. Keep it across
// draws. Switch tables and discard pending clicks when the scope changes.
type Shortcuts[ID comparable] struct {
	hints    []Hint
	targets  []shortcutTarget[ID]
	disabled []int
}

func copyCompact(s *string) *string {
	if s == nil {
		return nil
	}
	v := *s
	return &v
}

// NewShortcuts prepares 1..MaxHints entries. Invalid captions, invalid or
// duplicate chords (including disabled ones) and invalid hint text or
// priorities return ErrRange. A zero ID is a valid action.
func NewShortcuts[ID comparable](entries []Shortcut[ID]) (*Shortcuts[ID], error) {
	if len(entries) == 0 || len(entries) > MaxHints {
		return nil, ErrRange
	}
	s := &Shortcuts[ID]{hints: make([]Hint, len(entries)), targets: make([]shortcutTarget[ID], len(entries))}
	var zero ID
	remaining := MaxText
	for i, e := range entries {
		caption := e.Caption
		if e.Reminder {
			if e.ID != zero || e.Key != (Chord{}) || caption == "" {
				return nil, ErrRange
			}
		} else {
			name, err := e.Key.Caption()
			if err != nil {
				return nil, err
			}
			if caption == "" {
				caption = name
			}
			for _, prev := range s.targets[:i] {
				if prev.key == e.Key {
					return nil, ErrRange
				}
			}
			s.targets[i] = shortcutTarget[ID]{id: e.ID, key: e.Key, enabled: !e.Disabled, pointer: !e.KeyboardOnly}
		}
		if e.Caption != "" && (len(caption) > remaining || C.tidal_caption_valid(
			(*C.char)(unsafe.Pointer(unsafe.StringData(caption))), C.uint32_t(len(caption))) != 1) {
			return nil, ErrRange
		}
		if e.Priority < 0 || e.Priority > 255 {
			return nil, ErrRange
		}
		compact := ""
		if e.Compact != nil {
			compact = *e.Compact
		}
		for _, text := range [...]string{caption, e.Label, compact} {
			if len(text) > remaining || !utf8.ValidString(text) {
				return nil, ErrRange
			}
			remaining -= len(text)
		}
		s.hints[i] = Hint{Key: caption, Label: e.Label, Compact: copyCompact(e.Compact), Priority: e.Priority}
		if e.Disabled {
			s.disabled = append(s.disabled, i)
		}
	}
	return s, nil
}

// Hints returns an independent copy in the original order, suitable for a
// hint guide. Use Disabled for the corresponding unavailable entries.
func (s *Shortcuts[ID]) Hints() []Hint {
	h := append([]Hint(nil), s.hints...)
	for i := range h {
		h[i].Compact = copyCompact(h[i].Compact)
	}
	return h
}

// Disabled returns a copy of the disabled indices for a hint bar or guide.
func (s *Shortcuts[ID]) Disabled() []int { return append([]int(nil), s.disabled...) }

// Draw paints the bar with this table's disabled state. Leave opts.Disabled
// empty. Attempting to disable extra entries returns ErrRange.
func (s *Shortcuts[ID]) Draw(dst HintBarTarget, area Rect, opts HintBarOptions) (HintBarLayout, error) {
	if dst == nil || dst == (*Canvas)(nil) {
		return HintBarLayout{}, ErrClosed
	}
	if s == nil || len(s.hints) == 0 || !area.valid() {
		return HintBarLayout{}, ErrRange
	}
	if len(opts.Disabled) > 0 {
		want, err := hintDisabledMask(opts.Disabled, len(s.hints))
		have, _ := hintDisabledMask(s.disabled, len(s.hints))
		if err != nil || want&^have != 0 {
			return HintBarLayout{}, ErrRange
		}
	}
	opts.Disabled = s.disabled
	surface, area := dst.hintBarTarget(area)
	return surface.HintBar(area, s.hints, opts)
}

// MatchUnhandled looks up a key after the focused control has declined it.
// Non-key events never match. Hiding a hint for lack of space keeps its key.
func (s *Shortcuts[ID]) MatchUnhandled(e Event) (id ID, ok bool) {
	if s != nil && e.Kind == Key {
		key := Chord{Code: e.Code, Rune: e.Rune, Mods: e.Mods}
		for _, t := range s.targets {
			if t.enabled && t.key == key {
				return t.id, true
			}
		}
	}
	return id, false
}

// ActionAt resolves an original index after a completed click. Require
// press and release to hit the same item in the same scope and layout.
func (s *Shortcuts[ID]) ActionAt(index int) (id ID, ok bool) {
	if s != nil && index >= 0 && index < len(s.targets) {
		t := s.targets[index]
		if t.enabled && t.pointer {
			return t.id, true
		}
	}
	return id, false
}
