use crate::{
    check_abi, ffi, Button, Error, Event, Key, Modifiers, MouseKind, Rect, Result, Tidal, Track,
};
use std::{
    ops::Range,
    sync::{Arc, Weak},
};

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
    surface: Weak<()>,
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
    /// Resizing or dropping the surface invalidates activation and pointer hits
    /// until the next successful draw. Pass an empty area to [Self::draw] when
    /// hiding a list.
    ///
    /// [Self::set_len] allows immediate keyboard navigation and activation.
    /// An unmodified left press inside the invalidated viewport blocks
    /// activation until a successful redraw. Also check any host conditions
    /// such as a rejected filter edit before accepting a choice.
    pub fn activation_index(&self) -> Option<usize> {
        match self.viewport {
            Viewport::Blocked => None,
            _ if self.surface.strong_count() > 0 => self.selected(),
            _ => None,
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
                && self.surface.strong_count() > 0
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
    /// Resizing or replacing the grid during the callback stops the draw
    /// with [Error::InvalidDraw] and leaves the list inactive.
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
        let origin = ui.revision;
        for (offset, index) in visible.clone().enumerate() {
            let row = Rect::new(clipped.x, clipped.y + offset as u32, clipped.w, 1);
            paint(ui, row, index, index == self.cursor)?;
            if ui.revision != origin {
                return Err(Error::InvalidDraw);
            }
        }
        // Keyboard navigation may scroll before the next frame. Pointer
        // hits still refer to the records the user actually saw.
        if self.height() > 0 {
            self.surface = Arc::downgrade(ui.list_surface.get_or_insert_with(Arc::default));
            self.viewport = Viewport::Painted(visible);
        }
        Ok(())
    }
}

/// Cell dimensions and scroll position for [Tiles]. Defaults to one-cell
/// minima with no gaps, caps or scroll offset.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TileOptions {
    pub min_width: u32,
    pub min_height: u32,
    pub gap_x: u32,
    pub gap_y: u32,
    /// Zero allows as many columns as fit.
    pub max_columns: u32,
    /// Zero allows as many rows as fit.
    pub max_rows: u32,
    /// Requested first item. Layout aligns this index to a row boundary.
    pub first: usize,
    /// Scroll just enough to show this item, clamped to the last record.
    pub reveal: Option<usize>,
}

impl TileOptions {
    pub const fn new(min_width: u32, min_height: u32) -> Self {
        Self {
            min_width,
            min_height,
            gap_x: 0,
            gap_y: 0,
            max_columns: 0,
            max_rows: 0,
            first: 0,
            reveal: None,
        }
    }
}

impl Default for TileOptions {
    fn default() -> Self {
        Self::new(1, 1)
    }
}

/// One layout of a virtual card grid, independent of the underlying data.
/// Keep the painted layout for pointer hits. Rebuild on resize, passing
/// [Self::first] as the scroll anchor and the selection as [TileOptions::reveal].
/// Layout and queries allocate no per-item storage.
///
/// ```
/// use tidal_kit::{Key, Rect, TileOptions, Tiles};
/// let area = Rect::new(2, 1, 25, 6);
/// let mut options = TileOptions { gap_x: 1, ..TileOptions::new(12, 3) };
/// let tiles = Tiles::new(area, 100_000, options)?;
/// assert_eq!(tiles.visible(), 0..4);
/// assert_eq!(tiles.hit(14, 1), None); // Gap between columns.
/// options.reveal = tiles.step(3, Key::Down);
/// let next = Tiles::new(area, tiles.count(), options)?;
/// assert_eq!(next.visible(), 2..6);
/// assert_eq!(next.rect(5), Some(Rect::new(15, 4, 12, 3)));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Tiles(ffi::Tiles);

impl Tiles {
    /// Use absolute, clipped bounds ending at or before 8192 on each axis.
    /// Minima must be positive. Dimensions, gaps and caps are at most 8192.
    /// Count and first fit in u32. Reveal must be below u32::MAX.
    /// Invalid inputs return [Error::InvalidTiles]. An empty area disables
    /// navigation. A single tile can shrink below the requested minima.
    pub fn new(area: Rect, count: usize, options: TileOptions) -> Result<Self> {
        let word = |n: usize| u32::try_from(n).map_err(|_| Error::InvalidTiles);
        let count = word(count)?;
        let first = word(options.first)?;
        let reveal = match options.reveal {
            Some(i) if i < u32::MAX as usize => i as u32,
            Some(_) => return Err(Error::InvalidTiles),
            None => u32::MAX,
        };
        check_abi()?;
        let raw = ffi::TileOptions {
            min_width: options.min_width,
            min_height: options.min_height,
            gap_x: options.gap_x,
            gap_y: options.gap_y,
            max_columns: options.max_columns,
            max_rows: options.max_rows,
        };
        let mut out = ffi::Tiles::default();
        // SAFETY: both C-layout inputs and a disjoint writable output live
        // through this call. The native layout retains no references.
        let ok = unsafe { ffi::tidal_tiles_layout(&area, count, &raw, first, reveal, &mut out) };
        if ok == 1 {
            Ok(Self(out))
        } else {
            Err(Error::InvalidTiles)
        }
    }

    pub const fn area(&self) -> Rect {
        self.0.area
    }

    /// Total item count, including items outside this page.
    pub const fn count(&self) -> usize {
        self.0.count as usize
    }

    /// Actual first visible index, clamped to the last page.
    pub const fn first(&self) -> usize {
        self.0.first as usize
    }

    /// Exclusive upper bound of visible indices.
    pub const fn end(&self) -> usize {
        self.0.end as usize
    }

    /// Indices to paint, in row-major order.
    pub const fn visible(&self) -> Range<usize> {
        self.first()..self.end()
    }

    /// Column capacity, independent of item count.
    pub const fn columns(&self) -> usize {
        self.0.columns as usize
    }

    /// Row capacity, independent of item count.
    pub const fn rows(&self) -> usize {
        self.0.rows as usize
    }

    pub const fn gap_x(&self) -> u32 {
        self.0.gap_x
    }

    pub const fn gap_y(&self) -> u32 {
        self.0.gap_y
    }

    /// Absolute cell rectangle of a visible item.
    pub fn rect(&self, index: usize) -> Option<Rect> {
        let index = u32::try_from(index).ok()?;
        let mut out = Rect::default();
        // SAFETY: initialized immutable layout and separate rectangle output.
        let ok = unsafe { ffi::tidal_tiles_rect(&self.0, index, &mut out) };
        (ok == 1).then_some(out)
    }

    /// Resolve absolute cells. Gutters and unused slots return None.
    pub fn hit(&self, x: u32, y: u32) -> Option<usize> {
        // SAFETY: read-only query of an initialized layout with scalar coordinates.
        let i = unsafe { ffi::tidal_tiles_hit(&self.0, x, y) };
        (i != u32::MAX).then_some(i as usize)
    }

    /// Navigate from any valid index, including off-page items. Arrows never
    /// wrap. Page Up/Down move by the row capacity, and Home/End jump to
    /// the first/last item. Returns None for an invalid index or no change.
    pub fn step(&self, index: usize, code: Key) -> Option<usize> {
        let index = u32::try_from(index).ok()?;
        let (code, _) = code.encode()?;
        // SAFETY: read-only query of an initialized layout with scalar inputs.
        let i = unsafe { ffi::tidal_tiles_step(&self.0, index, code) };
        (i != u32::MAX).then_some(i as usize)
    }
}
