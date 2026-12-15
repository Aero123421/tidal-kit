//! Responsive shortcut rows with hit testing in terminal columns.
use crate::{
    check_abi, ffi, Align, Attrs, DesignSystem, Error, Event, Key, Modifiers, Rect, Result, Style,
    Theme, Tidal, MAX_TEXT_BYTES,
};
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

/// Default legend for an exact key, such as `Ctrl+s`, `Esc` or `↑`.
/// Character case is preserved. Invisible keys and function keys outside
/// F1..=F12 return [Error::InvalidHints].
pub fn key_caption(key: Key, mods: Modifiers) -> Result<String> {
    check_abi()?;
    let [_, code, cp, bits, ..] = Event::Key { key, mods }
        .words()
        .ok_or(Error::InvalidHints)?;
    let mut buf = [0; 24];
    // SAFETY: the native function writes at most the given byte capacity.
    let n = unsafe { ffi::tidal_key_caption(code, cp, bits, buf.as_mut_ptr(), buf.len() as u32) };
    if n == 0 {
        return Err(Error::InvalidHints);
    }
    let bytes = buf.get(..n as usize).ok_or(Error::WrongAbi)?;
    Ok(std::str::from_utf8(bytes)
        .map_err(|_| Error::WrongAbi)?
        .to_owned())
}

/// One action or display-only reminder in [Shortcuts].
#[derive(Debug, Clone, Copy)]
#[must_use]
pub struct Shortcut<'a, Id> {
    binding: Option<(Id, Key)>,
    mods: Modifiers,
    caption: Option<&'a str>,
    label: &'a str,
    compact: Option<&'a str>,
    priority: u8,
    disabled: bool,
    keyboard_only: bool,
}

impl<'a, Id> Shortcut<'a, Id> {
    /// Bind an unmodified key. Pointer activation is enabled by default.
    pub fn new(id: Id, key: Key, label: &'a str) -> Self {
        Self {
            binding: Some((id, key)),
            mods: Modifiers::default(),
            caption: None,
            label,
            compact: None,
            priority: 0,
            disabled: false,
            keyboard_only: false,
        }
    }

    /// Display a reminder such as “↑↓ Move” with no binding or action.
    pub fn reminder(caption: &'a str, label: &'a str) -> Self {
        Self {
            binding: None,
            mods: Modifiers::default(),
            caption: Some(caption),
            label,
            compact: None,
            priority: 0,
            disabled: false,
            keyboard_only: true,
        }
    }

    /// Require exactly these modifiers, including Shift if present.
    pub fn modifiers(mut self, mods: Modifiers) -> Self {
        self.mods = mods;
        self
    }

    /// Override the displayed key without changing its binding.
    pub fn caption(mut self, text: &'a str) -> Self {
        self.caption = Some(text);
        self
    }

    /// Allow a shorter label or an empty string for the key alone.
    pub fn compact(mut self, text: &'a str) -> Self {
        self.compact = Some(text);
        self
    }

    /// Higher priorities fit first.
    pub fn priority(mut self, priority: u8) -> Self {
        self.priority = priority;
        self
    }

    /// Disable both keyboard and pointer activation.
    pub fn disabled(mut self, disabled: bool) -> Self {
        self.disabled = disabled;
        self
    }

    /// Ignore pointer activation even when this hint is visible.
    pub fn keyboard_only(mut self) -> Self {
        self.keyboard_only = true;
        self
    }
}

/// Borrowed hints for a single scope, backed by a fixed-size array.
pub struct ShortcutHints<'a> {
    items: [Hint<'a>; HintLayout::MAX_ITEMS],
    len: usize,
}

impl<'a> std::ops::Deref for ShortcutHints<'a> {
    type Target = [Hint<'a>];

    fn deref(&self) -> &Self::Target {
        &self.items[..self.len]
    }
}

/// Immutable bindings for one command scope. Keep a set per screen or modal.
/// Offer input to the focused editor first, then match only unhandled keys
/// while focused. Discard pending clicks when the active scope changes.
///
/// ```
/// use tidal_kit::{Event, HintBarOptions, Key, Modifiers, Shortcut, Shortcuts, Tidal};
/// let ctrl = Modifiers { ctrl: true, ..Default::default() };
/// let keys = Shortcuts::new(&[
///     Shortcut::new("save", Key::Character('s'), "Save").modifiers(ctrl).priority(2),
///     Shortcut::reminder("↑↓", "Move"),
///     Shortcut::new("delete", Key::Delete, "Delete").disabled(true),
/// ])?;
/// let mut ui = Tidal::new(48, 1)?;
/// let opts = HintBarOptions { disabled: keys.disabled(), ..Default::default() };
/// let bar = ui.hint_bar(ui.area(), &keys.hints(), opts)?;
/// let cell = bar.slots()[0].key;
/// assert_eq!(bar.hit(cell.x, cell.y).and_then(|i| keys.action_at(i)), Some("save"));
/// let event = Event::Key { key: Key::Character('s'), mods: ctrl };
/// assert_eq!(keys.match_unhandled(event), Some("save"));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug)]
pub struct Shortcuts<'a, Id> {
    entries: Vec<(Shortcut<'a, Id>, String)>,
    disabled: Vec<usize>,
}

impl<'a, Id: Copy> Shortcuts<'a, Id> {
    /// Prepare 1..=64 entries with up to 1 MiB of combined hint text.
    /// Different keys may share an ID. Duplicate chords, even disabled
    /// ones, invalid keys and invisible captions return [Error::InvalidHints].
    pub fn new(entries: &[Shortcut<'a, Id>]) -> Result<Self> {
        if entries.is_empty() || entries.len() > HintLayout::MAX_ITEMS {
            return Err(Error::InvalidHints);
        }
        check_abi()?;
        let mut scope = Self {
            entries: Vec::with_capacity(entries.len()),
            disabled: Vec::new(),
        };
        let mut remaining = MAX_TEXT_BYTES;
        for (i, &entry) in entries.iter().enumerate() {
            let name = match entry.binding {
                Some((_, key)) => {
                    if entries[..i].iter().any(|prev| {
                        prev.binding.map(|(_, k)| k) == Some(key) && prev.mods == entry.mods
                    }) {
                        return Err(Error::InvalidHints);
                    }
                    key_caption(key, entry.mods)?
                }
                None if entry.mods == Modifiers::default() => String::new(),
                None => return Err(Error::InvalidHints),
            };
            if let Some(caption) = entry.caption {
                // SAFETY: the bounded caption stays live through validation.
                if caption.len() > remaining
                    || unsafe { ffi::tidal_caption_valid(caption.as_ptr(), caption.len() as u32) }
                        != 1
                {
                    return Err(Error::InvalidHints);
                }
            }
            for text in [
                entry.caption.unwrap_or(&name),
                entry.label,
                entry.compact.unwrap_or(""),
            ] {
                remaining = remaining
                    .checked_sub(text.len())
                    .ok_or(Error::InvalidHints)?;
            }
            if entry.disabled {
                scope.disabled.push(i);
            }
            scope.entries.push((entry, name));
        }
        Ok(scope)
    }

    /// Draw with [Tidal::hint_bar] or [Tidal::hint_guide] without allocating.
    pub fn hints(&self) -> ShortcutHints<'_> {
        let mut items = [Hint::new("", ""); HintLayout::MAX_ITEMS];
        for (slot, (e, name)) in items.iter_mut().zip(&self.entries) {
            *slot = Hint {
                key: e.caption.unwrap_or(name),
                label: e.label,
                compact: e.compact,
                priority: e.priority,
            };
        }
        ShortcutHints {
            items,
            len: self.entries.len(),
        }
    }

    /// Supply these original indices to the bar or guide's disabled option.
    pub fn disabled(&self) -> &[usize] {
        &self.disabled
    }

    /// Match exactly, even when a narrow row hides the hint. No event is consumed.
    pub fn match_unhandled(&self, event: Event) -> Option<Id> {
        let Event::Key { key, mods } = event else {
            return None;
        };
        self.entries.iter().find_map(|(e, _)| {
            let (id, bound) = e.binding?;
            (!e.disabled && key == bound && mods == e.mods).then_some(id)
        })
    }

    /// Resolve a completed click using the index from [HintBarLayout::hit].
    pub fn action_at(&self, index: usize) -> Option<Id> {
        let (e, _) = self.entries.get(index)?;
        let (id, _) = e.binding?;
        (!e.disabled && !e.keyboard_only).then_some(id)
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

fn raw_hints(items: &[Hint<'_>]) -> Result<[ffi::Hint; HintLayout::MAX_ITEMS]> {
    if items.len() > HintLayout::MAX_ITEMS {
        return Err(Error::InvalidHints);
    }
    let mut raw = [Hint::new("", "").raw(); HintLayout::MAX_ITEMS];
    for (dest, item) in raw.iter_mut().zip(items) {
        *dest = item.raw();
    }
    Ok(raw)
}

fn raw_index(index: Option<usize>, count: usize) -> Result<u32> {
    match index {
        None => Ok(0),
        Some(i) if i < count => Ok(i as u32 + 1),
        _ => Err(Error::InvalidHints),
    }
}

fn hints(
    ui: Option<&mut Tidal>,
    area: Rect,
    items: &[Hint<'_>],
    style: HintStyle,
) -> Result<HintLayout> {
    let raw = raw_hints(items)?;
    let pressed = raw_index(style.pressed, items.len())?;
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

/// Requested or actual shortcut bar appearance.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum HintVariant {
    #[default]
    Minimal,
    Keycaps,
    Segmented,
    Floating,
    Toolbar,
}

/// Interaction states use original, zero-based indices and never move items.
/// Override individual base styles or let the variant use the theme.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct HintBarOptions<'a> {
    pub variant: HintVariant,
    pub alignment: Align,
    /// Preferred columns between items. Zero requests two.
    pub gap: u32,
    /// Keep at least `gap` columns between items on the same row, even if fewer fit.
    pub keep_gap: bool,
    /// Accent this item's key and label without selecting it.
    pub primary: Option<usize>,
    /// Right-align this item and those after it. Earlier items align left.
    /// Overrides `alignment`.
    pub trailing: Option<usize>,
    /// Cells per side of the item. Keycaps also pad the key before the label.
    /// None uses the variant default.
    pub padding: Option<u32>,
    /// Allow additional rows when available.
    pub wrap: bool,
    /// None uses the variant default. Some("") suppresses the separator.
    pub separator: Option<&'a str>,
    /// Preferred minimum content widths before padding, in original item order.
    /// Supply at most one entry per item, each 0..=8192 columns. Zero and
    /// omitted entries use natural widths. Unused space never receives hits.
    /// Reservations drop together if needed to fit commands and captions.
    pub reserve: &'a [u32],
    pub hovered: Option<usize>,
    pub selected: Option<usize>,
    pub focused: Option<usize>,
    pub pressed: Option<usize>,
    /// Disabled shortcuts still occupy space but never receive hits.
    pub disabled: &'a [usize],
    pub theme: Theme,
    pub key: Option<Style>,
    pub label: Option<Style>,
    pub surface: Option<Style>,
    pub divider: Option<Style>,
}

impl Default for HintBarOptions<'_> {
    fn default() -> Self {
        Self {
            variant: HintVariant::Minimal,
            alignment: Align::Left,
            gap: 2,
            keep_gap: false,
            primary: None,
            trailing: None,
            padding: None,
            wrap: false,
            separator: None,
            reserve: &[],
            hovered: None,
            selected: None,
            focused: None,
            pressed: None,
            disabled: &[],
            theme: Theme::default(),
            key: None,
            label: None,
            surface: None,
            divider: None,
        }
    }
}

fn disabled_bits(indices: &[usize], count: usize) -> Result<(u32, u32)> {
    let mut bits = 0u64;
    for &i in indices {
        if i >= count || i >= HintLayout::MAX_ITEMS {
            return Err(Error::InvalidHints);
        }
        bits |= 1u64 << i;
    }
    Ok((bits as u32, (bits >> 32) as u32))
}

impl HintBarOptions<'_> {
    fn raw(&self, count: usize) -> Result<ffi::HintBarOptions> {
        if self.reserve.len() > count || self.reserve.iter().any(|&width| width > 8192) {
            return Err(Error::InvalidHints);
        }
        let (disabled_lo, disabled_hi) = disabled_bits(self.disabled, count)?;
        let overrides = u32::from(self.key.is_some())
            | (u32::from(self.label.is_some()) << 1)
            | (u32::from(self.surface.is_some()) << 2)
            | (u32::from(self.divider.is_some()) << 3)
            | (u32::from(self.keep_gap) << 4);
        Ok(ffi::HintBarOptions {
            variant: self.variant as u32,
            alignment: self.alignment as u32,
            gap: self.gap,
            padding: self.padding.map_or(0, |n| n.saturating_add(1)),
            wrap: self.wrap.into(),
            hovered: raw_index(self.hovered, count)?,
            selected: raw_index(self.selected, count)?,
            focused: raw_index(self.focused, count)?,
            pressed: raw_index(self.pressed, count)?,
            disabled_lo,
            disabled_hi,
            overrides,
            key: self.key.unwrap_or_default(),
            label: self.label.unwrap_or_default(),
            surface: self.surface.unwrap_or_default(),
            divider: self.divider.unwrap_or_default(),
            primary: raw_index(self.primary, count)?,
            trailing: raw_index(self.trailing, count)?,
            separator: self.separator.map_or(ptr::null(), str::as_ptr),
            separator_len: self
                .separator
                .map_or(0, |s| u32::try_from(s.len()).unwrap_or(u32::MAX)),
            reserve: if self.reserve.is_empty() {
                ptr::null()
            } else {
                self.reserve.as_ptr()
            },
            reserve_len: self.reserve.len() as u32,
        })
    }
}

/// Rectangles relative to the clipped bar, in terminal cells.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct HintPlacement {
    /// Full target including padding. Empty for hidden items.
    pub bounds: Rect,
    /// Key including any padding applied directly to it.
    pub cap: Rect,
    pub key: Rect,
    pub label: Rect,
    /// Divider before this item, outside the target.
    pub separator: Rect,
    pub compact: bool,
    pub disabled: bool,
}

impl HintPlacement {
    /// Caption chosen for the corresponding item. Check bounds for visibility.
    pub fn label_text(self, item: Hint<'_>) -> &str {
        if self.compact {
            item.compact.unwrap_or(item.label)
        } else {
            item.label
        }
    }
}

/// Owned geometry, safe to retain after the items and options expire.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HintBarLayout {
    /// Includes the border of a floating bar.
    pub frame: Rect,
    /// Floating and toolbar bars can fall back to keycaps in short areas.
    pub variant: HintVariant,
    pub gap: u32,
    pub padding: u32,
    /// Resolved 0xRRGGBB background beneath the bar.
    pub background: u32,
    pub shown: usize,
    count: usize,
    slots: [HintPlacement; Self::MAX_ITEMS],
}

impl Default for HintBarLayout {
    fn default() -> Self {
        Self {
            frame: Rect::default(),
            variant: HintVariant::Minimal,
            gap: 0,
            padding: 0,
            background: 0,
            shown: 0,
            count: 0,
            slots: [HintPlacement::default(); Self::MAX_ITEMS],
        }
    }
}

impl HintBarLayout {
    pub const MAX_ITEMS: usize = HintLayout::MAX_ITEMS;

    /// One placement per input, including hidden items.
    pub fn slots(&self) -> &[HintPlacement] {
        &self.slots[..self.count]
    }

    /// Original index at a local column and row. Skips disabled items and gaps.
    pub fn hit(&self, x: u32, y: u32) -> Option<usize> {
        self.slots().iter().position(|slot| {
            let r = slot.bounds;
            !slot.disabled && x >= r.x && x - r.x < r.w && y >= r.y && y - r.y < r.h
        })
    }
}

/// Measure a bar without opening a screen. Both dimensions must be 0..=8192.
/// Use the clipped size to match [Tidal::hint_bar].
pub fn measure_hint_bar(
    width: u32,
    height: u32,
    items: &[Hint<'_>],
    options: HintBarOptions<'_>,
) -> Result<HintBarLayout> {
    check_abi()?;
    hint_bar(None, Rect::new(0, 0, width, height), items, options)
}

impl Tidal {
    /// Paint a responsive bar, clearing only the first `frame.h` rows across
    /// the clipped width. The layout takes local coordinates for pointer events.
    /// Invalid indices, colors, gap or padding above 8192, over 64 items or
    /// over 1 MiB of combined text including the separator return
    /// [Error::InvalidHints] before painting.
    ///
    /// ```
    /// use tidal_kit::{Hint, HintBarOptions, HintVariant, Theme, ThemePreset, Tidal};
    /// let mut ui = Tidal::new(32, 3)?;
    /// let items = [Hint::new("S", "保存"), Hint::new("Esc", "Cancel")];
    /// let options = HintBarOptions {
    ///     variant: HintVariant::Floating,
    ///     theme: Theme::preset(ThemePreset::Harbor)?,
    ///     disabled: &[1],
    ///     ..Default::default()
    /// };
    /// let layout = ui.hint_bar(ui.area(), &items, options)?;
    /// let key = layout.slots()[0].key;
    /// assert_eq!(layout.hit(key.x, key.y), Some(0));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn hint_bar(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        options: HintBarOptions<'_>,
    ) -> Result<HintBarLayout> {
        hint_bar(Some(self), area, items, options)
    }
}

fn hint_bar(
    ui: Option<&mut Tidal>,
    area: Rect,
    items: &[Hint<'_>],
    options: HintBarOptions<'_>,
) -> Result<HintBarLayout> {
    with_hint_bar(items, options, |raw, opts, slots, out| {
        // SAFETY: the optional screen is exclusive. Input and output slices
        // have equal lengths and all borrowed strings live through the call.
        unsafe {
            ffi::tidal_hint_bar(
                ui.map_or(ptr::null_mut(), |ui| ui.ctx.as_ptr()),
                &area,
                raw.as_ptr(),
                raw.len() as u32,
                opts,
                &options.theme,
                slots.as_mut_ptr(),
                out,
            )
        }
    })?
    .ok_or(Error::WrongAbi)
}

// Both painters consume identical records. Keep their storage and borrowed
// strings alive together, then decode the common cell layout only on success.
pub(crate) fn with_hint_bar(
    items: &[Hint<'_>],
    options: HintBarOptions<'_>,
    paint: impl FnOnce(
        &[ffi::Hint],
        &ffi::HintBarOptions,
        &mut [ffi::HintPlacement],
        &mut ffi::HintBarLayout,
    ) -> u32,
) -> Result<Option<HintBarLayout>> {
    let raw = raw_hints(items)?;
    let raw_options = options.raw(items.len())?;
    let mut slots = [ffi::HintPlacement::default(); HintBarLayout::MAX_ITEMS];
    let mut out = ffi::HintBarLayout::default();
    let shown = paint(
        &raw[..items.len()],
        &raw_options,
        &mut slots[..items.len()],
        &mut out,
    );
    if shown == u32::MAX {
        return Err(Error::InvalidHints);
    }
    if shown == u32::MAX - 1 {
        // TIDAL_PIXELS_USE_CELLS
        return Ok(None);
    }
    let mut layout = HintBarLayout {
        frame: out.frame,
        variant: match out.variant {
            0 => HintVariant::Minimal,
            1 => HintVariant::Keycaps,
            2 => HintVariant::Segmented,
            3 => HintVariant::Floating,
            4 => HintVariant::Toolbar,
            _ => return Err(Error::WrongAbi),
        },
        gap: out.gap,
        padding: out.padding,
        background: out.background,
        shown: shown as usize,
        count: items.len(),
        ..Default::default()
    };
    for (dest, slot) in layout.slots.iter_mut().zip(&slots[..items.len()]) {
        *dest = HintPlacement {
            bounds: slot.bounds,
            cap: slot.cap,
            key: slot.key,
            label: slot.label,
            separator: slot.separator,
            compact: slot.compact != 0,
            disabled: slot.disabled != 0,
        };
    }
    Ok(Some(layout))
}

#[cfg(feature = "pixels")]
impl Tidal {
    /// Draw [Self::hint_bar] and try to queue a high-resolution overlay for
    /// the next presentation. The grid keeps readable text for snapshots,
    /// unsupported glyphs, cell-only terminals and resource limits.
    ///
    /// Dedicate one reusable [crate::PixelSurface] to these draws. The
    /// overlay can resize and overwrite it. Headless and monochrome draws
    /// leave it untouched. Always use the returned cell layout for input.
    ///
    /// ```
    /// use tidal_kit::{Hint, HintBarOptions, PixelSurface, Tidal};
    /// let mut scratch = PixelSurface::new(1, 1)?;
    /// let mut ui = Tidal::new(32, 1)?;
    /// let items = [Hint::new("S", "Save"), Hint::new("Esc", "Cancel")];
    /// let layout = ui.present_hint_bar(ui.area(), &items, HintBarOptions::default(), &mut scratch)?;
    /// assert_eq!(layout.hit(0, 0), Some(0));
    /// assert!(ui.snapshot()?.contains("Save"));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn present_hint_bar(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        options: HintBarOptions<'_>,
        scratch: &mut crate::PixelSurface,
    ) -> Result<HintBarLayout> {
        let mut area = self.area().intersection(area);
        let cells = self.hint_bar(area, items, options)?;
        if cells.shown == 0 {
            return Ok(cells);
        }
        // Use the complete rows cleared by the cell painter, including
        // alignment space. Further failures only skip the optional overlay.
        area.h = cells.frame.h;
        let mut m = ffi::OverlayMetrics::default();
        // SAFETY: the grid is exclusive and the C-layout records are disjoint.
        if unsafe { ffi::tidal_overlay_size(self.ctx.as_ptr(), &area, &mut m) } != 1 {
            return Ok(cells);
        }
        if (scratch.width(), scratch.height()) != (m.width, m.height)
            && scratch.resize(m.width, m.height).is_err()
        {
            return Ok(cells);
        }
        let image = Rect::new(0, 0, m.width, m.height);
        let Ok(Some(painted)) = scratch.hint_bar(image, m.cell_w, m.cell_h, items, options) else {
            return Ok(cells);
        };
        if painted.cells == cells && painted.clip == image {
            let rgb = scratch.rgb();
            // SAFETY: the separate surface keeps these tightly packed bytes
            // live until copied. PixelSurface caps byte length below u32::MAX.
            unsafe {
                ffi::tidal_overlay_rgb(
                    self.ctx.as_ptr(),
                    &area,
                    rgb.as_ptr(),
                    rgb.len() as u32,
                    m.width,
                    m.height,
                    cells.background,
                );
            }
        }
        Ok(cells)
    }
}

/// A position in a shortcut guide. The default is the first shortcut.
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct GuidePosition {
    /// Zero-based index in the original hint slice.
    pub item: u32,
    /// Wrapped line within a shortcut taller than the viewport.
    pub line: u32,
}

/// Layout and state for [Tidal::hint_guide].
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct HintGuideOptions<'a> {
    /// Keep the returned position across resizes to follow the same shortcut.
    pub first: GuidePosition,
    /// Columns between key and caption. Zero selects two.
    pub gap: u32,
    /// Stack the caption below the key if fewer columns remain. Zero selects twelve.
    pub min_label: u32,
    /// Original indices, as in [HintBarOptions::disabled]. Disabled items stay visible.
    pub disabled: &'a [usize],
}

/// Owned navigation targets and geometry for a clipped guide.
/// At a boundary, movement in that direction returns the current position.
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct HintGuideLayout {
    /// Actual first position after fitting the available space.
    pub first: GuidePosition,
    pub previous: GuidePosition,
    pub next: GuidePosition,
    pub page_up: GuidePosition,
    pub page_down: GuidePosition,
    pub last: GuidePosition,
    /// Exclusive end of the visible range, starting at `first.item`.
    pub end: u32,
    /// Total number of hints.
    pub count: u32,
    /// Visible rows.
    pub rows: u32,
    /// Rows needed to show every item at this width.
    pub total_rows: u32,
    /// Aligned caption column. Long keys can stack individually. Zero stacks all keys.
    pub label_x: u32,
}

/// Measure a shortcut guide without a terminal. Set height to zero to get
/// [HintGuideLayout::total_rows] before sizing a dialog, or use the clipped
/// dimensions to match [Tidal::hint_guide]. Width, height, gap and minimum
/// caption width must each be at most 8192 cells.
pub fn measure_hint_guide(
    width: u32,
    height: u32,
    items: &[Hint<'_>],
    options: HintGuideOptions<'_>,
    system: &DesignSystem<'_>,
) -> Result<HintGuideLayout> {
    hint_guide(None, Rect::new(0, 0, width, height), items, options, system)
}

impl Tidal {
    /// Clear the clipped area and show full captions in declaration order,
    /// including shortcuts omitted by [Self::hint_bar]. The design system's
    /// title and body styles apply to keys and captions. Keys are display text.
    ///
    /// Set `options.first` to a returned position such as `layout.page_down`
    /// and redraw to scroll. For Home, use [GuidePosition::default].
    /// Up to 64 hints and 1 MiB of UTF-8 including compact captions.
    pub fn hint_guide(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        options: HintGuideOptions<'_>,
        system: &DesignSystem<'_>,
    ) -> Result<HintGuideLayout> {
        hint_guide(Some(self), area, items, options, system)
    }
}

fn hint_guide(
    ui: Option<&mut Tidal>,
    area: Rect,
    items: &[Hint<'_>],
    options: HintGuideOptions<'_>,
    system: &DesignSystem<'_>,
) -> Result<HintGuideLayout> {
    let raw = raw_hints(items)?;
    let (disabled_lo, disabled_hi) = disabled_bits(options.disabled, items.len())?;
    let opts = ffi::HintGuideOptions {
        first: options.first,
        gap: options.gap,
        min_label: options.min_label,
        disabled_lo,
        disabled_hi,
    };
    system.with_system(|sys| {
        let mut out = HintGuideLayout::default();
        // SAFETY: the optional screen is exclusive, the C-layout output is
        // disjoint, and all strings and style patches live through this call.
        let ok = unsafe {
            ffi::tidal_hint_guide(
                ui.map_or(ptr::null_mut(), |ui| ui.ctx.as_ptr()),
                &area,
                sys,
                raw.as_ptr(),
                items.len() as u32,
                &opts,
                &mut out,
            )
        };
        (ok == 1).then_some(out).ok_or(Error::InvalidHints)
    })
}
