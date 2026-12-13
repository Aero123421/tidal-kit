//! Indexed, read-only text with stable UTF-8 byte offsets.
use super::{check_abi, ffi, size, Error, FilterIndex, Rect, Result, Style, Tidal, Wrap};
use std::{ffi::c_void, ops::Range, ptr::NonNull};

/// An exact, half-open byte match from [Document::find].
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DocumentRange {
    pub start: u32,
    pub end: u32,
}

impl DocumentRange {
    /// Index [Document::text] or construct a [DocumentSpan].
    pub fn range(self) -> Range<usize> {
        self.start as usize..self.end as usize
    }
}

/// One wrapped row. Bytes between `end` and `next` are dropped spaces
/// or a hard line break. A final line break adds no extra row.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DocumentRow {
    pub start: u32,
    pub end: u32,
    pub next: u32,
}

impl DocumentRow {
    /// Displayed bytes in [Document::text], excluding the break.
    pub fn range(self) -> Range<usize> {
        self.start as usize..self.end as usize
    }
}

/// Zero-based wrapped row and cell column, independent of scrolling.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DocumentPosition {
    pub row: u32,
    pub column: u32,
}

/// The glyph under a cell and its application tag (zero by default).
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct DocumentHit {
    pub start: u32,
    pub end: u32,
    pub tag: u32,
}

impl DocumentHit {
    /// The entire glyph in [Document::text], even for an ellipsis.
    pub fn range(self) -> Range<usize> {
        self.start as usize..self.end as usize
    }
}

/// Style and optional action tag for a half-open range of UTF-8 bytes.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct DocumentSpan {
    start: u32,
    end: u32,
    fg: u32,
    bg: u32,
    attrs: u32,
    tag: u32,
}

// A document is at most 1 MiB, so oversized offsets remain invalid.
fn offset(byte: usize) -> u32 {
    u32::try_from(byte).unwrap_or(u32::MAX)
}

impl DocumentSpan {
    /// [Document::set_spans] and [Document::draw] validate ranges and RGB colors.
    pub fn new(range: Range<usize>, style: Style) -> Self {
        Self {
            start: offset(range.start),
            end: offset(range.end),
            fg: style.fg,
            bg: style.bg,
            attrs: style.attrs.0,
            tag: 0,
        }
    }

    /// Attach an application ID for [Document::hit].
    pub const fn with_tag(mut self, tag: u32) -> Self {
        self.tag = tag;
        self
    }
}

/// Read-only text with an index of wrapped rows. For a scrolling pane, call
/// [reflow](Self::reflow) when the width changes, then [draw](Self::draw)
/// from the first visible row. For a one-off draw see [Tidal::wrapped_text].
///
/// Store selection and search results as byte offsets so they survive reflow.
/// Offsets are zero-based UTF-8 scalar boundaries. Ranges exclude the end.
///
/// ```
/// use tidal_kit::{Attrs, Document, DocumentSpan, Rect, Style, Tidal, Wrap};
/// let mut ui = Tidal::new(16, 2)?;
/// let mut doc = Document::new("Build #42\nRead log", 16, Wrap::Word)?;
/// let base = Style::default();
/// let link = doc.find("log", 0, 1)?[0].range();
/// doc.set_spans(&[DocumentSpan::new(link.clone(), base.with(Attrs::UNDERLINE)).with_tag(42)])?;
/// let first = doc.locate(link.start)?.unwrap().row;
/// let mark = DocumentSpan::new(link, base.with(Attrs::REVERSE));
/// doc.draw(&mut ui, Rect::new(0, 0, 16, 2), first, base, Some(mark))?;
/// let hit = doc.hit(5, first)?.unwrap();
/// assert_eq!(hit.tag, 42);
/// assert_eq!(&doc.text()[hit.range()], "l");
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct Document {
    handle: NonNull<c_void>,
    len: usize,
}

impl Drop for Document {
    fn drop(&mut self) {
        // SAFETY: sole owner, and no borrowed text can outlive this handle.
        unsafe { ffi::tidal_document_destroy(self.handle.as_ptr()) }
    }
}

fn optional<T>(status: u32, out: T) -> Result<Option<T>> {
    match status {
        0 => Ok(None),
        1 => Ok(Some(out)),
        _ => Err(Error::InvalidDocument),
    }
}

impl Document {
    pub const MAX_MATCHES: usize = 4096;
    pub const MAX_SPANS: usize = 65_536;

    /// Copy up to 1 MiB once. Width is 0..=8192 cells. Zero hides all rows
    /// while keeping search and selection available.
    pub fn new(text: &str, width: u32, wrap: Wrap) -> Result<Self> {
        if width > 8192 {
            return Err(Error::InvalidWrapWidth);
        }
        let len = size(text)?;
        check_abi()?;
        // SAFETY: the native document copies the checked UTF-8 slice.
        let handle = NonNull::new(unsafe {
            ffi::tidal_document_create(text.as_ptr(), len, width, wrap as u32)
        })
        .ok_or(Error::Allocation)?;
        Ok(Self {
            handle,
            len: text.len(),
        })
    }

    /// Borrow the original UTF-8 without copying or rescanning it.
    pub fn text(&self) -> &str {
        if self.len == 0 {
            return "";
        }
        // SAFETY: create copied exactly len UTF-8 bytes. For nonempty input
        // the pointer stays non-null and immutable until destroy.
        unsafe {
            let data = ffi::tidal_document_data(self.handle.as_ptr());
            std::str::from_utf8_unchecked(std::slice::from_raw_parts(data, self.len))
        }
    }

    /// Number of wrapped rows in the current layout.
    pub fn rows(&self) -> u32 {
        // SAFETY: the handle is live.
        unsafe { ffi::tidal_document_rows(self.handle.as_ptr()) }
    }

    /// Rebuild the index and return the new row count. Preserves spans and
    /// text on success and the entire previous layout on failure.
    pub fn reflow(&mut self, width: u32, wrap: Wrap) -> Result<u32> {
        if width > 8192 {
            return Err(Error::InvalidWrapWidth);
        }
        // SAFETY: exclusive access to a live document.
        match unsafe { ffi::tidal_document_reflow(self.handle.as_ptr(), width, wrap as u32) } {
            u32::MAX => Err(Error::Allocation),
            count => Ok(count),
        }
    }

    /// Get a zero-based wrapped row, or None past the end.
    pub fn row(&self, row: u32) -> Result<Option<DocumentRow>> {
        let mut out = DocumentRow::default();
        // SAFETY: live document and a writable C-layout output.
        let status = unsafe { ffi::tidal_document_row(self.handle.as_ptr(), row, &mut out) };
        optional(status, out)
    }

    /// Find a byte's cell, or None for an empty or hidden layout. Interior
    /// offsets snap to the glyph start. Dropped bytes and EOF map to row end.
    pub fn locate(&self, byte: usize) -> Result<Option<DocumentPosition>> {
        let mut out = DocumentPosition::default();
        // SAFETY: live document and a writable C-layout output.
        let status =
            unsafe { ffi::tidal_document_locate(self.handle.as_ptr(), offset(byte), &mut out) };
        optional(status, out)
    }

    /// Hit-test a document cell. Subtract the pane origin and add the first
    /// visible row to the local y coordinate. Either half of a wide glyph
    /// yields the same result. Trailing blank cells yield None.
    pub fn hit(&self, column: u32, row: u32) -> Result<Option<DocumentHit>> {
        let mut out = DocumentHit::default();
        // SAFETY: live document and a writable C-layout output.
        let status =
            unsafe { ffi::tidal_document_hit(self.handle.as_ptr(), column, row, &mut out) };
        optional(status, out)
    }

    /// Replace up to 65,536 sorted, non-overlapping, nonempty spans. The
    /// first span touching a glyph styles and tags the entire glyph. Pass
    /// an empty slice to clear. Invalid input leaves previous spans intact.
    pub fn set_spans(&mut self, spans: &[DocumentSpan]) -> Result<()> {
        if spans.len() > Self::MAX_SPANS {
            return Err(Error::InvalidDocument);
        }
        // SAFETY: native code copies the bounded C-layout slice during this call.
        match unsafe {
            ffi::tidal_document_set_spans(self.handle.as_ptr(), spans.as_ptr(), spans.len() as u32)
        } {
            1 => Ok(()),
            _ => Err(Error::InvalidDocument),
        }
    }

    /// Order endpoints and expand to whole display glyphs and CRLF pairs.
    /// An empty selection snaps left and remains empty.
    pub fn selection(&self, anchor: usize, cursor: usize) -> Result<Range<usize>> {
        let mut out = DocumentRange::default();
        // SAFETY: live document and a writable C-layout output.
        match unsafe {
            ffi::tidal_document_selection(
                self.handle.as_ptr(),
                offset(anchor),
                offset(cursor),
                &mut out,
            )
        } {
            1 => Ok(out.range()),
            _ => Err(Error::InvalidDocument),
        }
    }

    /// Borrow the text covered by [Self::selection].
    pub fn selected_text(&self, anchor: usize, cursor: usize) -> Result<&str> {
        Ok(&self.text()[self.selection(anchor, cursor)?])
    }

    /// Find up to 4096 non-overlapping matches from `start` without wrapping.
    /// Uses Unicode simple folding without normalization. Matches can span
    /// part of a glyph. Queries may contain up to 512 UTF-8 bytes. Empty
    /// queries return no matches. Resume at the last match's exclusive end.
    pub fn find(&self, query: &str, start: usize, limit: usize) -> Result<Vec<DocumentRange>> {
        if limit > Self::MAX_MATCHES {
            return Err(Error::InvalidDocument);
        }
        let mut out = Vec::new();
        out.try_reserve_exact(limit)
            .map_err(|_| Error::Allocation)?;
        out.resize(limit, DocumentRange::default());
        let count = self.find_into(query, start, &mut out)?;
        out.truncate(count);
        Ok(out)
    }

    /// Like [Self::find], writing into up to 4096 caller-owned slots.
    /// Returns the number written. Queries may contain up to 512 UTF-8 bytes.
    pub fn find_into(&self, query: &str, start: usize, out: &mut [DocumentRange]) -> Result<usize> {
        if out.len() > Self::MAX_MATCHES || query.len() > FilterIndex::MAX_QUERY_BYTES {
            return Err(Error::InvalidDocument);
        }
        // SAFETY: bounded, disjoint slices stay live and no pointers are retained.
        let count = unsafe {
            ffi::tidal_document_find(
                self.handle.as_ptr(),
                query.as_ptr(),
                query.len() as u32,
                offset(start),
                out.as_mut_ptr(),
                out.len() as u32,
            )
        } as usize;
        if count > out.len() {
            return Err(Error::InvalidDocument);
        }
        Ok(count)
    }

    /// Draw from wrapped row `first` and return the visible row count.
    /// Narrow areas clip without reflow. Clear unused cells separately.
    /// An optional highlight overrides styles for whole glyphs without
    /// changing tags. An empty highlight is valid. Use 24-bit RGB colors.
    pub fn draw(
        &self,
        ui: &mut Tidal,
        area: Rect,
        first: u32,
        base: Style,
        highlight: Option<DocumentSpan>,
    ) -> Result<u32> {
        // SAFETY: the exclusive screen, document, area and optional span live
        // through the call. Drawing retains no pointers.
        match unsafe {
            ffi::tidal_document_draw(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                &area,
                first,
                base.fg,
                base.bg,
                base.attrs.0,
                highlight.as_ref().map_or(std::ptr::null(), |span| span),
            )
        } {
            u32::MAX => Err(Error::InvalidDocument),
            rows => Ok(rows),
        }
    }
}
