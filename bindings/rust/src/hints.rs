//! Responsive shortcut rows with hit testing in terminal columns.
use crate::{check_abi, ffi, Align, Attrs, Error, Rect, Result, Style, Theme, Tidal};
use std::ptr;

/// One shortcut. Text is borrowed only until layout or drawing returns.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Hint<'a> {
    pub key: &'a str,
    pub label: &'a str,
    /// None requires the full label. Some("") permits a bare key.
    pub compact: Option<&'a str>,
    /// Higher priorities fit first. Earlier hints win ties.
    pub priority: u8,
}

impl<'a> Hint<'a> {
    /// A full label with priority zero.
    pub const fn new(key: &'a str, label: &'a str) -> Self {
        Self {
            key,
            label,
            compact: None,
            priority: 0,
        }
    }

    fn raw(self) -> ffi::Hint {
        // Native validation rejects lengths above the shared 1 MiB budget.
        // Saturate instead of wrapping an oversized string to a short prefix.
        let len = |s: &str| u32::try_from(s.len()).unwrap_or(u32::MAX);
        ffi::Hint {
            key: self.key.as_ptr(),
            key_len: len(self.key),
            label: self.label.as_ptr(),
            label_len: len(self.label),
            compact: self.compact.map_or(ptr::null(), str::as_ptr),
            compact_len: self.compact.map_or(0, len),
            priority: self.priority.into(),
        }
    }
}

/// Appearance of a shortcut row. The default uses [Theme::default].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HintStyle {
    /// Preferred gap in columns. Shrinks to one before labels are shortened.
    pub gap: u32,
    pub alignment: Align,
    pub key: Style,
    pub label: Style,
    /// Original zero-based index. Adds reverse and underline without moving items.
    pub pressed: Option<usize>,
}

impl HintStyle {
    /// Bold keys, muted captions, left alignment and a two-cell gap.
    pub const fn themed(theme: Theme) -> Self {
        Self {
            gap: 2,
            alignment: Align::Left,
            key: Style::new(theme.fg, theme.bg).with(Attrs::BOLD),
            label: Style::new(theme.muted, theme.bg),
            pressed: None,
        }
    }
}

impl Default for HintStyle {
    fn default() -> Self {
        Self::themed(Theme::default())
    }
}

/// One shortcut's position relative to the clipped hint row.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct HintSpan {
    pub x: u32,
    /// Zero if hidden.
    pub width: u32,
    /// The shorter label or bare key was used.
    pub compact: bool,
}

impl HintSpan {
    pub fn contains(self, column: u32) -> bool {
        column >= self.x && column - self.x < self.width
    }
}

/// Owned positions in original item order. No text or screen borrow is retained.
/// The default is empty, suitable for a control before its first draw.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HintLayout {
    /// Number of visible items.
    pub shown: usize,
    /// Occupied columns including gaps, excluding alignment padding.
    pub width: u32,
    count: usize,
    slots: [HintSpan; Self::MAX_ITEMS],
}

impl Default for HintLayout {
    fn default() -> Self {
        Self {
            count: 0,
            shown: 0,
            width: 0,
            slots: [HintSpan::default(); Self::MAX_ITEMS],
        }
    }
}

impl HintLayout {
    pub const MAX_ITEMS: usize = 64;

    /// One span per supplied item, including hidden items.
    pub fn spans(&self) -> &[HintSpan] {
        &self.slots[..self.count]
    }

    /// Return the original item index at a local column, or None for a gap or padding.
    pub fn hit(&self, column: u32) -> Option<usize> {
        self.spans().iter().position(|span| span.contains(column))
    }
}

/// Measure a shortcut row without opening a screen. Width is 0..=8192 cells.
/// A zero width hides all items. Limits and selection rules match [Tidal::hints].
pub fn layout_hints(width: u32, items: &[Hint<'_>], style: HintStyle) -> Result<HintLayout> {
    check_abi()?;
    hints(None, Rect::new(0, 0, width, 1), items, style)
}

impl Tidal {
    /// Replace the first visible row with whole shortcuts in declaration
    /// order. Reserve the shortest permitted forms in priority order, then
    /// expand labels and gaps when space permits. Does not handle input.
    ///
    /// Layout and drawing use fixed storage for up to 64 shortcuts and
    /// borrow at most 1 MiB of combined UTF-8 text. Invalid limits,
    /// colors or pressed indices return [Error::InvalidHints] before drawing.
    ///
    /// ```
    /// use tidal_kit::{Hint, HintStyle, Rect, Tidal, layout_hints};
    /// let items = [
    ///     Hint::new("F1", "Help"),
    ///     Hint { key: "Esc", label: "Cancel", compact: Some(""), priority: 2 },
    /// ];
    /// let mut ui = Tidal::new(16, 3)?;
    /// let bar = Rect::new(2, 2, 8, 1);
    /// let style = HintStyle::default();
    /// let layout = ui.hints(bar, &items, style)?;
    /// assert_eq!(layout, layout_hints(bar.w, &items, style)?);
    /// assert_eq!(layout.hit(0), Some(1)); // Esc alone
    /// assert_eq!(layout.hit(3), None);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn hints(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        style: HintStyle,
    ) -> Result<HintLayout> {
        hints(Some(self), area, items, style)
    }
}

fn hints(
    ui: Option<&mut Tidal>,
    area: Rect,
    items: &[Hint<'_>],
    style: HintStyle,
) -> Result<HintLayout> {
    if items.len() > HintLayout::MAX_ITEMS {
        return Err(Error::InvalidHints);
    }
    let pressed = match style.pressed {
        None => 0,
        Some(i) if i < items.len() => i as u32 + 1,
        _ => return Err(Error::InvalidHints),
    };
    let options = ffi::HintStyle {
        gap: style.gap,
        alignment: style.alignment as u32,
        pressed,
        key_fg: style.key.fg,
        key_bg: style.key.bg,
        key_attrs: style.key.attrs.0,
        label_fg: style.label.fg,
        label_bg: style.label.bg,
        label_attrs: style.label.attrs.0,
    };
    let mut raw = [Hint::new("", "").raw(); HintLayout::MAX_ITEMS];
    for (dest, item) in raw.iter_mut().zip(items) {
        *dest = item.raw();
    }
    let mut spans = [ffi::HintSpan::default(); HintLayout::MAX_ITEMS];
    // SAFETY: the optional screen is exclusive. Both disjoint arrays have
    // capacity for all items. Their UTF-8 slices remain live for this call,
    // including a non-null empty string when a bare key is allowed.
    let shown = unsafe {
        ffi::tidal_hints(
            ui.map_or(ptr::null_mut(), |ui| ui.ctx.as_ptr()),
            &area,
            raw.as_ptr(),
            items.len() as u32,
            if style == HintStyle::default() {
                ptr::null()
            } else {
                &options
            },
            spans.as_mut_ptr(),
        )
    };
    if shown == u32::MAX {
        return Err(Error::InvalidHints);
    }
    let mut layout = HintLayout {
        count: items.len(),
        shown: shown as usize,
        ..Default::default()
    };
    let mut first = None;
    for (dest, span) in layout.slots.iter_mut().zip(&spans[..items.len()]) {
        if span.width != 0 {
            // Visible entries are ordered and bounded by the grid width.
            layout.width = span.x + span.width - *first.get_or_insert(span.x);
            *dest = HintSpan {
                x: span.x,
                width: span.width,
                compact: span.compact != 0,
            };
        }
    }
    Ok(layout)
}
