//! Virtual data grids. The application owns the records and their order.
use crate::{check_abi, ffi, Align, Error, Event, Rect, Result, Theme, Tidal};
use std::{ffi::c_void, ops::Range, ptr::NonNull};

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GridOrder {
    Ascending = 1,
    Descending = 2,
}

/// A requested or applied order. Column numbers are zero-based.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct GridSort {
    pub column: usize,
    pub order: GridOrder,
}

impl GridSort {
    fn decode(column: u32, order: u32) -> Result<Self> {
        let order = match order {
            1 => GridOrder::Ascending,
            2 => GridOrder::Descending,
            _ => return Err(Error::InvalidGrid),
        };
        Ok(Self {
            column: column as usize,
            order,
        })
    }
}

/// Outcome of [DataGrid::handle]. Only `Ignored` leaves the input for shortcuts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GridEffect {
    Ignored,
    /// Consumed without a visible change, for example at a boundary.
    Handled,
    /// Repaint after navigation, selection or drag cancellation.
    Changed,
    /// Enter on a cell in the current display order.
    Activate {
        row: usize,
        column: usize,
    },
    /// Apply the order in your model before calling [DataGrid::set_sort].
    Sort(GridSort),
    /// The grid has already changed this column's width. Redraw it.
    Resized {
        column: usize,
        width: u32,
    },
}

/// Active cell and rectangular selection in the current display order.
/// Both selection ranges are half-open and empty when there are no rows.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GridState {
    pub rows: usize,
    pub columns: usize,
    /// Requested number of pinned columns. See [GridFrame::frozen].
    pub frozen: usize,
    /// None for an empty grid. Header navigation still works.
    pub row: Option<usize>,
    pub column: usize,
    pub selected_rows: Range<usize>,
    pub selected_columns: Range<usize>,
    pub sort: Option<GridSort>,
    pub dragging: bool,
}

/// One visible column. All horizontal coordinates are absolute cells.
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct GridSpan {
    column: u32,
    pub x: u32,
    /// Clipped content width, excluding the separator.
    pub width: u32,
    separator: u32,
}

impl GridSpan {
    /// Original column index. A scroll can leave a gap after the pinned columns.
    pub const fn column(self) -> usize {
        self.column as usize
    }

    /// Position of the separator to the right, if visible.
    pub fn separator(self) -> Option<u32> {
        (self.separator != u32::MAX).then_some(self.separator)
    }
}

/// Absolute, clipped geometry of a frame. The spans borrow grid storage.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GridFrame<'a> {
    /// Half-open display row range, excluding the header and blank rows.
    pub rows: Range<usize>,
    pub spans: &'a [GridSpan],
    /// Actual number of pinned columns. Narrow layouts prioritize the active cell.
    pub frozen: usize,
    pub header: Rect,
    pub body: Rect,
    /// Vertical scrollbar and thumb. Empty when absent.
    pub track: Rect,
    pub thumb: Rect,
}

impl GridFrame<'_> {
    /// Absolute content rectangle of a visible body cell. Use display row
    /// and column indices, even when the first visible cell is scrolled.
    pub fn cell(&self, row: usize, column: usize) -> Option<Rect> {
        if !self.rows.contains(&row) {
            return None;
        }
        let index = self
            .spans
            .binary_search_by_key(&column, |s| s.column())
            .ok()?;
        let span = self.spans[index];
        let offset = u32::try_from(row - self.rows.start).ok()?;
        Some(Rect::new(
            span.x,
            self.body.y.checked_add(offset)?,
            span.width,
            1,
        ))
    }
}

impl ffi::GridFrame {
    fn view<'a>(&self, spans: &'a [GridSpan]) -> GridFrame<'a> {
        GridFrame {
            rows: self.first as usize..self.end as usize,
            spans: &spans[..self.count as usize],
            frozen: self.frozen as usize,
            header: self.header,
            body: self.body,
            track: self.track,
            thumb: self.thumb,
        }
    }
}

/// Presentation settings for [DataGrid::draw].
#[derive(Debug, Clone, Copy)]
pub struct GridOptions<'a> {
    /// One per configured column, or an empty slice for left alignment.
    pub alignments: &'a [Align],
    pub theme: Theme,
    /// Whether this control owns keyboard focus. Defaults to true.
    pub focused: bool,
}

impl Default for GridOptions<'_> {
    fn default() -> Self {
        Self {
            alignments: &[],
            theme: Theme::default(),
            focused: true,
        }
    }
}

/// A virtual table with a movable active cell, range selection, pinned columns
/// and column resizing. Only visible cells are fetched. Keep the grid between
/// frames and notify it of source changes with [Self::set_rows] or
/// [Self::append_rows] for a growing feed.
///
/// ```
/// use tidal_kit::{Align, DataGrid, GridOptions, Tidal};
/// let records = [["Build", "17"], ["Test", "23"], ["Deploy", "1"]];
/// let mut grid = DataGrid::new(records.len(), &[12, 6], 1)?;
/// grid.select(1, 1, false)?;
/// let mut ui = Tidal::new(24, 5)?;
/// let area = ui.area();
/// let options = GridOptions { alignments: &[Align::Left, Align::Right], ..Default::default() };
/// let frame = grid.draw(&mut ui, area, &["Task", "Count"], options,
///     |row, col| Ok(records[row][col]))?;
/// assert_eq!(frame.rows, 0..3);
/// let state = grid.state()?;
/// assert_eq!(records[state.row.unwrap()][state.column], "23");
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct DataGrid {
    handle: NonNull<c_void>,
    spans: Vec<GridSpan>,
    labels: Labels,
}

impl Drop for DataGrid {
    fn drop(&mut self) {
        // SAFETY: this is the sole owner of the controller.
        unsafe { ffi::tidal_grid_destroy(self.handle.as_ptr()) }
    }
}

fn word(value: usize) -> Result<u32> {
    u32::try_from(value).map_err(|_| Error::InvalidGrid)
}

fn check(status: u32) -> Result<()> {
    if status == 1 {
        Ok(())
    } else {
        Err(Error::InvalidGrid)
    }
}

// Offsets delimit borrowed text copied into one reusable row-major batch.
#[derive(Default)]
struct Labels {
    data: Vec<u8>,
    offsets: Vec<u32>,
}

impl Labels {
    fn reset(&mut self, count: usize) -> Result<()> {
        self.data.clear();
        self.offsets.clear();
        self.offsets
            .try_reserve(count + 1)
            .map_err(|_| Error::Allocation)?;
        self.offsets.push(0);
        Ok(())
    }

    fn push(&mut self, label: &str) -> Result<()> {
        if label.len() > (16 << 20) - self.data.len() {
            return Err(Error::GridBatchFull);
        }
        self.data
            .try_reserve(label.len())
            .map_err(|_| Error::Allocation)?;
        self.data.extend_from_slice(label.as_bytes());
        self.offsets.push(self.data.len() as u32);
        Ok(())
    }
}

impl DataGrid {
    /// Up to `u32::MAX` rows. Supply 1..=256 widths of 1..=8192 cells.
    /// The first `frozen` columns stay on the left when they fit.
    pub fn new(rows: usize, widths: &[u32], frozen: usize) -> Result<Self> {
        let rows = word(rows)?;
        if !(1..=256).contains(&widths.len())
            || frozen > widths.len()
            || widths.iter().any(|w| !(1..=8192).contains(w))
        {
            return Err(Error::InvalidGrid);
        }
        check_abi()?;
        let mut spans = Vec::new();
        spans
            .try_reserve_exact(widths.len())
            .map_err(|_| Error::Allocation)?;
        spans.resize(widths.len(), GridSpan::default());
        // SAFETY: widths is bounded and copied during this call. A successful
        // call returns a fresh allocation owned by this grid.
        let handle = NonNull::new(unsafe {
            ffi::tidal_grid_create(rows, widths.as_ptr(), widths.len() as u32, frozen as u32)
        })
        .ok_or(Error::Allocation)?;
        Ok(Self {
            handle,
            spans,
            labels: Labels::default(),
        })
    }

    /// Call after filtering, sorting or replacing the source, even when the
    /// count stays the same. Redraw before accepting pointer hits again.
    /// After replacing painted rows, Enter waits for a successful visible
    /// draw or a keyboard move to a different cell.
    pub fn set_rows(&mut self, rows: usize) -> Result<()> {
        // SAFETY: a live exclusive handle and a checked scalar.
        check(unsafe { ffi::tidal_grid_set_rows(self.handle.as_ptr(), word(rows)?) })
    }

    /// Add rows after an unchanged prefix. Preserve selection, ordering and
    /// drag previews. Redraw to expose new rows to pointer input. Adding zero
    /// is a no-op. Totals above `u32::MAX` fail without changing the grid.
    pub fn append_rows(&mut self, additional: usize) -> Result<()> {
        // SAFETY: a live exclusive handle and a checked increment.
        check(unsafe { ffi::tidal_grid_append_rows(self.handle.as_ptr(), word(additional)?) })
    }

    /// Restore the selection, scroll and column width from before a drag.
    /// Returns true if a repaint is needed. When using [crate::FocusRouter],
    /// deliver the routed event first so a regular release can commit.
    /// Then cancel if the grid no longer has capture. Check again after sync.
    pub fn cancel_drag(&mut self) -> bool {
        // SAFETY: exclusive access to the live grid.
        unsafe { ffi::tidal_grid_cancel_drag(self.handle.as_ptr()) == 1 }
    }

    /// Pin a prefix of columns. Pass zero to unpin all.
    pub fn freeze(&mut self, frozen: usize) -> Result<()> {
        // SAFETY: a live exclusive handle. Native code checks the column count.
        check(unsafe { ffi::tidal_grid_freeze(self.handle.as_ptr(), word(frozen)?) })
    }

    /// Select a cell. With `extend`, keep the old anchor and extend the range.
    pub fn select(&mut self, row: usize, column: usize, extend: bool) -> Result<()> {
        // SAFETY: exclusive access. Native code validates both indices.
        check(unsafe {
            ffi::tidal_grid_select(
                self.handle.as_ptr(),
                word(row)?,
                word(column)?,
                extend.into(),
            )
        })
    }

    /// Mark the applied sort direction, or clear it with `None`. The grid
    /// never reorders records. See [GridEffect::Sort].
    pub fn set_sort(&mut self, sort: Option<GridSort>) -> Result<()> {
        let (column, order) = match sort {
            Some(s) => (word(s.column)?, s.order as u32),
            None => (0, 0),
        };
        // SAFETY: a live exclusive handle and scalar options.
        check(unsafe { ffi::tidal_grid_set_sort(self.handle.as_ptr(), column, order) })
    }

    /// Configured content width before clipping, or None for an invalid column.
    pub fn width(&self, column: usize) -> Option<u32> {
        let column = u32::try_from(column).ok()?;
        // SAFETY: read-only access to a live grid.
        let width = unsafe { ffi::tidal_grid_width(self.handle.as_ptr(), column) };
        (width != 0).then_some(width)
    }

    /// Set one column's content width in cells, excluding the separator.
    pub fn set_width(&mut self, column: usize, width: u32) -> Result<()> {
        // SAFETY: exclusive handle. Native code validates both scalars.
        check(unsafe { ffi::tidal_grid_set_width(self.handle.as_ptr(), word(column)?, width) })
    }

    pub fn state(&self) -> Result<GridState> {
        let mut s = ffi::GridState::default();
        // SAFETY: read-only access and a disjoint repr(C) output.
        check(unsafe { ffi::tidal_grid_get_state(self.handle.as_ptr(), &mut s) })?;
        Ok(GridState {
            rows: s.rows as usize,
            columns: s.columns as usize,
            frozen: s.frozen as usize,
            row: (s.rows != 0).then_some(s.row as usize),
            column: s.column as usize,
            selected_rows: s.row_start as usize..s.row_end as usize,
            selected_columns: s.column_start as usize..s.column_end as usize,
            sort: if s.order == 0 {
                None
            } else {
                Some(GridSort::decode(s.sort_column, s.order)?)
            },
            dragging: s.dragging != 0,
        })
    }

    /// Absolute bounds of the current cell in the last committed grid layout.
    /// Returns `None` before drawing, after an invalidation or failed draw,
    /// and when the current cell is outside that layout. Redraw after resizing.
    /// This checks geometry only. It cannot tell whether terminal output
    /// finished or another control covers the cell.
    pub fn cursor_bounds(&self) -> Option<Rect> {
        let mut area = Rect::default();
        // SAFETY: the live grid is read-only and the repr(C) output is disjoint.
        let ok = unsafe { ffi::tidal_grid_cursor_bounds(self.handle.as_ptr(), &mut area) };
        (ok == 1).then_some(area)
    }

    /// Route focused keys and absolute pointer events. Forward releases,
    /// focus loss and paste start during a drag. Tab belongs to the host.
    /// Keyboard activation works before the first draw. Once a draw starts,
    /// Enter waits for a successful layout with a visible cursor. Navigation
    /// can then move past that layout before the next draw. For actions that
    /// require a visible cell, also check [Self::cursor_bounds].
    pub fn handle(&mut self, event: Event) -> Result<GridEffect> {
        let Some(words) = event.words() else {
            return Ok(GridEffect::Ignored);
        };
        let words = words.map(u32::to_le);
        let mut out = ffi::GridEffect::default();
        // SAFETY: six aligned input words and a distinct repr(C) output.
        let result = unsafe { ffi::tidal_grid_event(self.handle.as_ptr(), &words, &mut out) };
        let column = out.column as usize;
        Ok(match result {
            0 => GridEffect::Ignored,
            1 => GridEffect::Handled,
            2 => GridEffect::Changed,
            3 => GridEffect::Activate {
                row: out.row as usize,
                column,
            },
            4 => GridEffect::Sort(GridSort::decode(out.column, out.value)?),
            5 => GridEffect::Resized {
                column,
                width: out.value,
            },
            _ => return Err(Error::InvalidGrid),
        })
    }

    fn begin(&mut self, ui: &mut Tidal, area: Rect) -> Result<ffi::GridFrame> {
        let mut raw = ffi::GridFrame::default();
        // SAFETY: both handles are live. The frame and initialized spans
        // provide separate output storage for all configured columns.
        check(unsafe {
            ffi::tidal_grid_begin(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                &area,
                &mut raw,
                self.spans.as_mut_ptr(),
                self.spans.len() as u32,
            )
        })?;
        Ok(raw)
    }

    /// Paint headers and visible body labels in one batch. Supply one header
    /// per configured column. The provider runs once per visible cell in
    /// row-major order and may return borrowed text or owned strings.
    ///
    /// Up to 16 MiB of visible UTF-8 labels, including headers, are packed
    /// into reusable storage. On provider failure nothing is painted, and
    /// pointer hits stay disabled until the next successful draw.
    pub fn draw<S: AsRef<str>>(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        headers: &[impl AsRef<str>],
        options: GridOptions<'_>,
        mut cell: impl FnMut(usize, usize) -> Result<S>,
    ) -> Result<GridFrame<'_>> {
        let raw = self.begin(ui, area)?;
        let columns = self.spans.len();
        if headers.len() != columns
            || !(options.alignments.is_empty() || options.alignments.len() == columns)
        {
            return Err(Error::InvalidGrid);
        }
        let frame = raw.view(&self.spans);
        let count = (usize::from(frame.header.h != 0) + frame.rows.len()) * frame.spans.len();
        self.labels.reset(count)?;
        if frame.header.h != 0 {
            for span in frame.spans {
                self.labels.push(headers[span.column()].as_ref())?;
            }
        }
        for row in frame.rows.clone() {
            for span in frame.spans {
                self.labels.push(cell(row, span.column())?.as_ref())?;
            }
        }
        let alignments = if options.alignments.is_empty() {
            std::ptr::null()
        } else {
            options.alignments.as_ptr().cast()
        };
        // SAFETY: both handles remain exclusively borrowed. The bounded data
        // and count+1 offsets are live and disjoint. Align has repr(u32),
        // with either one entry per configured column or a null pointer.
        check(unsafe {
            ffi::tidal_grid_paint(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                raw.ticket,
                self.labels.data.as_ptr(),
                self.labels.data.len() as u32,
                self.labels.offsets.as_ptr(),
                count as u32,
                alignments,
                options.focused.into(),
                &options.theme,
            )
        })?;
        Ok(frame)
    }

    /// Paint custom content instead of packing labels. Only a successful
    /// callback publishes the new hit regions. Failed callbacks may leave
    /// partial changes on the screen. Do not resize or replace the surface.
    pub fn with_layout<T>(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        paint: impl FnOnce(&mut Tidal, GridFrame<'_>) -> Result<T>,
    ) -> Result<T> {
        let raw = self.begin(ui, area)?;
        let origin = ui.revision;
        let value = paint(ui, raw.view(&self.spans))?;
        if origin != ui.revision {
            return Err(Error::InvalidGrid);
        }
        // SAFETY: the private ticket came from this grid. The callback
        // cannot access the exclusively borrowed grid or commit it again.
        check(unsafe { ffi::tidal_grid_commit(self.handle.as_ptr(), raw.ticket) })?;
        Ok(value)
    }
}
