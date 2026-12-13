//! Unified and side-by-side text patch viewer.
use super::{check_abi, ffi, widgets::drawn, Error, Event, Rect, Result, Theme, Tidal};
use std::{ffi::c_void, marker::PhantomData, ptr::NonNull, rc::Rc};

/// Current position, effective layout and patch statistics from [DiffView::info].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DiffInfo {
    pub files: usize,
    pub hunks: usize,
    pub additions: usize,
    pub deletions: usize,
    /// Unified rows, including hunk headers and missing-newline notes.
    pub rows: usize,
    /// Zero-based unified row index, stable across layout changes.
    pub selected: Option<usize>,
    /// Zero-based hunk containing the selected row.
    pub hunk: Option<usize>,
    /// Effective paired layout. Read after drawing.
    pub split: bool,
    /// Horizontal scroll in terminal columns.
    pub offset: usize,
}

/// A read-only unified patch with keyboard navigation and optional paired rows.
///
/// ```
/// use tidal_kit::{DiffView, Theme, Tidal};
/// let mut diff = DiffView::new("@@ -1 +1 @@\n-old\n+new\n")?;
/// diff.set_split(true)?;
/// assert!(diff.find("NEW", false)?);
/// assert_eq!(diff.info()?.selected, Some(2));
/// diff.clear_match();
/// assert!(diff.select_row(1));
/// let mut ui = Tidal::new(80, 8)?;
/// let area = ui.area();
/// diff.draw(&mut ui, area, Theme::default())?;
/// let info = diff.info()?;
/// assert!(info.split);
/// assert_eq!((info.additions, info.deletions, info.rows), (1, 1, 3));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct DiffView {
    handle: NonNull<c_void>,
    _owner: PhantomData<Rc<()>>,
}

impl Drop for DiffView {
    fn drop(&mut self) {
        // SAFETY: this view owns the native handle and the copied patch.
        unsafe { ffi::tidal_diff_destroy(self.handle.as_ptr()) }
    }
}

impl DiffView {
    /// Copy and index a UTF-8 unified patch. Empty input is valid.
    /// Returns [Error::Diff] for malformed patches, allocation failure or
    /// exceeding 8 MiB, 100,000 indexed rows or 10,000 hunks.
    pub fn new(patch: &str) -> Result<Self> {
        if patch.len() > 8 << 20 {
            return Err(Error::Diff);
        }
        check_abi()?;
        // SAFETY: the length fits u32 and the native view copies all bytes.
        let handle =
            NonNull::new(unsafe { ffi::tidal_diff_create(patch.as_ptr(), patch.len() as u32) })
                .ok_or(Error::Diff)?;
        Ok(Self {
            handle,
            _owner: PhantomData,
        })
    }

    /// Request paired rows. Draw again to apply the layout. Views narrower
    /// than 72 columns automatically fall back to unified lines.
    pub fn set_split(&mut self, enabled: bool) -> Result<()> {
        // SAFETY: exclusive access to a live view and a 0 or 1 mode.
        match unsafe { ffi::tidal_diff_set_split(self.handle.as_ptr(), enabled.into()) } {
            1 => Ok(()),
            _ => Err(Error::Diff),
        }
    }

    /// Select a zero-based unified row, clearing the highlight and horizontal
    /// offset. Returns false without moving for a row outside the patch.
    pub fn select_row(&mut self, row: usize) -> bool {
        if row >= u32::MAX as usize {
            return false;
        }
        // SAFETY: exclusive view, with a one-based index that fits u32.
        unsafe { ffi::tidal_diff_select_row(self.handle.as_ptr(), row as u32 + 1) == 1 }
    }

    /// Select a row or Dusk overview group at absolute, zero-based grid
    /// coordinates. Redraw on true. Returns false before drawing or on a miss.
    pub fn select_at(&mut self, x: u32, y: u32) -> bool {
        // SAFETY: exclusive access to the live view and scalar coordinates.
        unsafe { ffi::tidal_diff_select_at(self.handle.as_ptr(), x, y) == 1 }
    }

    /// Select and highlight the next (or previous if `backwards`) matching
    /// context or changed line. Wraps once, using Unicode simple case folding.
    /// Redraw even on `Ok(false)` since a miss, including an empty query,
    /// clears the highlight without moving. The byte length must fit u32.
    pub fn find(&mut self, query: &str, backwards: bool) -> Result<bool> {
        let len = u32::try_from(query.len()).map_err(|_| Error::Diff)?;
        // SAFETY: the exclusive view borrows the UTF-8 query only for this call.
        match unsafe {
            ffi::tidal_diff_find(self.handle.as_ptr(), query.as_ptr(), len, backwards.into())
        } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Error::Diff),
        }
    }

    /// Remove the search highlight without moving the selection or viewport.
    pub fn clear_match(&mut self) {
        // SAFETY: exclusive access to a live view.
        unsafe { ffi::tidal_diff_clear_match(self.handle.as_ptr()) }
    }

    /// Move with arrows, Page Up/Down, Home/End, n/p for hunks or 0 for
    /// the left edge. Returns true when the host should redraw.
    pub fn handle(&mut self, event: Event) -> Result<bool> {
        let Some(words) = event.words() else {
            return Ok(false);
        };
        let raw = words.map(u32::to_le);
        // SAFETY: six aligned words valid for the call and a live, unique view.
        match unsafe { ffi::tidal_diff_event(self.handle.as_ptr(), raw.as_ptr()) } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Error::Diff),
        }
    }

    /// Paint the visible rows inside the clipped area.
    pub fn draw(&mut self, ui: &mut Tidal, area: Rect, theme: Theme) -> Result<()> {
        // SAFETY: distinct, exclusive handles with borrowed geometry and colors.
        drawn(unsafe { ffi::tidal_diff_draw(self.handle.as_ptr(), ui.ctx.as_ptr(), &area, &theme) })
    }

    /// Paint syntax colors, inline edits and a hunk overview. The first
    /// call builds the pairing index even when the layout is unified.
    pub fn draw_dusk(&mut self, ui: &mut Tidal, area: Rect) -> Result<()> {
        // SAFETY: distinct, exclusive handles and geometry borrowed for this call.
        drawn(unsafe { ffi::tidal_diff_draw_dusk(self.handle.as_ptr(), ui.ctx.as_ptr(), &area) })
    }

    /// Read the current status. Empty patches have no selected row or hunk.
    pub fn info(&self) -> Result<DiffInfo> {
        let mut raw = ffi::DiffInfo::default();
        // SAFETY: the live view writes to a separate C-layout output record.
        if unsafe { ffi::tidal_diff_get_info(self.handle.as_ptr(), &mut raw) } != 1 {
            return Err(Error::Diff);
        }
        let index = |value: u32| value.checked_sub(1).map(|i| i as usize);
        Ok(DiffInfo {
            files: raw.files as usize,
            hunks: raw.hunks as usize,
            additions: raw.additions as usize,
            deletions: raw.deletions as usize,
            rows: raw.rows as usize,
            selected: index(raw.selected),
            hunk: index(raw.hunk),
            split: raw.split != 0,
            offset: raw.offset as usize,
        })
    }
}
