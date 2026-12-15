//go:build cgo && (linux || darwin || (windows && amd64))

package tidal

// GuidePosition identifies an input item and a wrapped line within it.
// Both indices start at zero. Line is used only for items taller than the view.
type GuidePosition struct {
	Item, Line int
}

// HintGuideOptions configures the full captions for the same shortcuts
// used by HintBar. The zero value starts at the top with the Harbor theme.
type HintGuideOptions struct {
	First    GuidePosition
	Gap      int          // Space between keys and captions. Zero selects two cells.
	MinLabel int          // Minimum caption width before stacking. Zero selects 12 cells.
	Disabled []int        // Zero-based indices of unavailable commands.
	System   DesignSystem // PartTitle styles keys and PartBody styles captions.
}

// HintGuideLayout describes the visible items [First.Item, End) and the
// positions to pass as First for navigation. Movement stops at either end.
type HintGuideLayout struct {
	First, Previous, Next, PageUp, PageDown, Last GuidePosition
	End, Count                                    int // Exclusive visible end and total number of inputs.
	Rows, TotalRows                               int // Occupied rows and full height at this width.
	LabelX                                        int // Aligned caption column. Long keys can stack individually. Zero stacks all keys.
}

// MeasureHintGuide lays out up to MaxHints full captions without drawing.
// Dimensions, Gap and MinLabel are in 0..MaxAxis. The MaxText byte budget
// includes keys, labels and compact alternatives even though the guide
// always uses full labels.
func MeasureHintGuide(width, height int, items []Hint, options HintGuideOptions) (HintGuideLayout, error) {
	if width < 0 || height < 0 || width > MaxAxis || height > MaxAxis {
		return HintGuideLayout{}, ErrRange
	}
	return hintGuide(nil, Rect{Width: width, Height: height}, items, options)
}

// HintGuide clears the clipped area and draws the full shortcut captions.
// Invalid inputs return ErrRange without drawing. Keep the returned First
// position across resizes to follow the same item.
func (s *Surface) HintGuide(area Rect, items []Hint, options HintGuideOptions) (HintGuideLayout, error) {
	if !area.valid() {
		return HintGuideLayout{}, ErrRange
	}
	st, err := s.acquire()
	if err != nil {
		return HintGuideLayout{}, err
	}
	defer st.mu.Unlock()
	return hintGuide(st.ptr, area, items, options)
}

// HintGuide draws in a local rectangle clipped to this canvas.
func (c Canvas) HintGuide(area Rect, items []Hint, options HintGuideOptions) (HintGuideLayout, error) {
	return c.surface.HintGuide(c.absolute(area), items, options)
}
