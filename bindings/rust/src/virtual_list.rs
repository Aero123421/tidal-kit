use crate::{Button, Event, Key, Modifiers, MouseKind, Rect, Result, Tidal, Track};
use std::ops::Range;

/// Selection and scrolling for one-line rows in a caller-owned collection.
///
/// The list stores only indices and geometry. Use [Self::set_len] when your
/// collection changes and [Self::select] to locate a record after reordering.
/// For growing collections, pair with [crate::Field] and [crate::FilterIndex].
/// For a fixed menu with built-in text search, see [crate::Picker].
///
/// ```
/// use tidal_kit::{Align, Theme, Tidal, VirtualList};
/// let mut ui = Tidal::new(30, 3)?;
/// let mut list = VirtualList::new(100_000);
/// list.select(99_999);
/// let area = ui.area();
/// list.draw(&mut ui, area, |ui, row, index, selected| {
///     let mark = if selected { ">" } else { " " };
///     ui.label(row, &format!("{mark} Job {}", index + 1), Align::Left, Theme::default())
/// })?;
/// assert_eq!(list.visible(), 99_997..100_000);
/// assert_eq!(list.activation_index(), Some(99_999));
/// assert!(ui.snapshot()?.contains("> Job 100000"));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug, Default, Clone)]
pub struct VirtualList {
    len: usize,
    cursor: usize,
    first: usize,
    area: Rect,
    viewport: Viewport,
}

#[derive(Debug, Default, Clone)]
enum Viewport {
    /// Hidden, incomplete, or a press landed on a stale row.
    #[default]
    Blocked,
    /// The viewport has room, but only keyboard selection is reliable.
    Changed,
    Painted(Range<usize>),
}

impl VirtualList {
    /// Start on the first row, or with no selection for an empty collection.
    pub fn new(len: usize) -> Self {
        Self {
            len,
            ..Self::default()
        }
    }

    /// Total number of records, including those outside the viewport.
    pub fn len(&self) -> usize {
        self.len
    }

    /// True when there are no records.
    pub fn is_empty(&self) -> bool {
        self.len == 0
    }

    /// Keep the current index when possible, clamping to the last remaining
    /// record. Refilling an empty list selects the first record. Call this
    /// after a reorder too, to ignore pointer input until a successful draw.
    pub fn set_len(&mut self, len: usize) {
        if matches!(self.viewport, Viewport::Painted(_)) {
            self.viewport = Viewport::Changed;
        }
        self.len = len;
        self.select(self.cursor);
    }

    /// The model's zero-based selection, or None for an empty collection.
    /// Use [Self::activation_index] for commands such as Enter.
    pub fn selected(&self) -> Option<usize> {
        (!self.is_empty()).then_some(self.cursor)
    }

    /// The row to act on, if the last draw succeeded and had room for rows.
    /// Pass an empty area to [Self::draw] when hiding a list.
    ///
    /// [Self::set_len] allows immediate keyboard navigation and activation.
    /// An unmodified left press inside the invalidated viewport blocks
    /// activation until a successful redraw. Also check any host conditions
    /// such as a rejected filter edit before accepting a choice.
    pub fn activation_index(&self) -> Option<usize> {
        match self.viewport {
            Viewport::Blocked => None,
            _ => self.selected(),
        }
    }

    /// Clamp the index and scroll just enough to reveal it. Returns whether
    /// the index moved. Before the first draw, scrolling is deferred.
    pub fn select(&mut self, index: usize) -> bool {
        let old = self.cursor;
        self.cursor = index.min(self.len.saturating_sub(1));
        self.reveal();
        old != self.cursor
    }

    fn height(&self) -> usize {
        if self.area.w == 0 {
            0
        } else {
            self.area.h as usize
        }
    }

    fn reveal(&mut self) {
        let height = self.height();
        self.first = self.first.min(self.cursor);
        if height > 0 {
            // Keep the cursor visible and fill any space below the final row.
            let earliest = (self.cursor + 1).saturating_sub(height);
            self.first = self.first.clamp(earliest, self.len.saturating_sub(height));
        }
    }

    /// Rows to paint using the most recent clipped geometry. Empty before
    /// the first draw or when either dimension is zero.
    pub fn visible(&self) -> Range<usize> {
        let height = self.height();
        if height == 0 {
            return 0..0;
        }
        self.first..self.first.saturating_add(height).min(self.len)
    }

    /// Move on unmodified arrows (up/down), Home, End, Page Up/Down (one
    /// viewport, minimum one row), wheel presses (three rows), or left press.
    /// Returns true only when selection changes. Mouse coordinates are absolute.
    /// Route keys to the focused list. Paste and activation are left to the app.
    pub fn handle(&mut self, event: Event) -> bool {
        let page = self.height().max(1);
        let index = match event {
            Event::Key { key, mods } if mods == Modifiers::default() => match key {
                Key::Up => self.cursor.saturating_sub(1),
                Key::Down => self.cursor + 1,
                Key::Home => 0,
                Key::End => self.len.saturating_sub(1),
                Key::PageUp => self.cursor.saturating_sub(page),
                Key::PageDown => self.cursor.saturating_add(page),
                _ => return false,
            },
            Event::Mouse {
                button,
                kind: MouseKind::Press,
                x,
                y,
                mods,
            } if mods == Modifiers::default()
                && x >= self.area.x
                && y >= self.area.y
                && x - self.area.x < self.area.w
                && y - self.area.y < self.area.h =>
            {
                let painted = match &self.viewport {
                    Viewport::Painted(rows) if !rows.is_empty() => rows,
                    Viewport::Changed if button == Button::Left => {
                        self.viewport = Viewport::Blocked;
                        return false;
                    }
                    _ => return false,
                };
                match button {
                    Button::WheelUp => self.cursor.saturating_sub(3),
                    Button::WheelDown => self.cursor.saturating_add(3),
                    Button::Left => match painted.clone().nth((y - self.area.y) as usize) {
                        Some(index) => index,
                        None => return false,
                    },
                    _ => return false,
                }
            }
            _ => return false,
        };
        self.select(index)
    }

    /// Clip to the grid and call `paint(ui, row, index, selected)` once per
    /// visible record in order, stopping at the first error. The row is an
    /// absolute one-line rectangle. Use [Tidal::view] to clip a custom row
    /// painter to it, or pass it directly to [Tidal::label].
    /// Clear the background yourself before drawing to erase stale rows.
    /// Do not resize the grid during the callback.
    pub fn draw(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        mut paint: impl FnMut(&mut Tidal, Rect, usize, bool) -> Result<()>,
    ) -> Result<()> {
        self.viewport = Viewport::Blocked;
        let [clipped] = ui.rows(area, 0, [Track::Flex(1)])?;
        self.area = clipped;
        self.reveal();
        let visible = self.visible();
        for (offset, index) in visible.clone().enumerate() {
            let row = Rect::new(clipped.x, clipped.y + offset as u32, clipped.w, 1);
            paint(ui, row, index, index == self.cursor)?;
        }
        // Keyboard navigation may scroll before the next frame. Pointer
        // hits still refer to the records the user actually saw.
        if self.height() > 0 {
            self.viewport = Viewport::Painted(visible);
        }
        Ok(())
    }
}
