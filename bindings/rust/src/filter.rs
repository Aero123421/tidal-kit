//! Unicode substring matching over caller-owned labels.
use super::{check_abi, ffi, Error, Rect, Result, Style, Tidal};
use std::ops::Range;

/// First case-insensitive substring as a half-open byte range in the original
/// label. The range can differ in length from the query. An empty query
/// matches `0..0`. Invalid UTF-8 bytes in a label interrupt a match.
///
/// Uses Unicode 17.0.0 simple case folding without normalization or expansion.
/// The label can be up to 64 MiB, the query up to 512 UTF-8 bytes.
///
/// ```
/// use tidal_kit::find;
/// let label = "海Kſ";
/// let range = find(label, "ks")?.unwrap();
/// assert_eq!(range, 3..8);
/// assert_eq!(&label[range], "Kſ");
/// assert_eq!(find("Straße", "strasse")?, None);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn find(label: impl AsRef<[u8]>, query: &str) -> Result<Option<Range<usize>>> {
    let label = label.as_ref();
    if label.len() > FilterIndex::MAX_BYTES || query.len() > FilterIndex::MAX_QUERY_BYTES {
        return Err(Error::InvalidFilter);
    }
    check_abi()?;
    let mut out = [0; 2];
    // SAFETY: the bounded slices and separate two-word output live through
    // this call. The native matcher retains no pointers.
    let result = unsafe {
        ffi::tidal_find(
            label.as_ptr(),
            label.len() as u32,
            query.as_ptr(),
            query.len() as u32,
            &mut out,
        )
    };
    match result {
        0 => Ok(None),
        1 => Ok(Some(out[0] as usize..out[1] as usize)),
        _ => Err(Error::InvalidFilter),
    }
}

/// A single search result row. All ranges are half-open.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Excerpt {
    /// Visible bytes in the original text, excluding markers.
    pub source: Range<usize>,
    /// Visible part of the expanded match, also in original bytes.
    pub hit: Range<usize>,
    /// Cells relative to the row. If no cluster fits, highlight the marker alone.
    pub highlight: Range<u32>,
    /// Total width including any markers.
    pub cells: u32,
    /// Draw a leading ellipsis.
    pub leading: bool,
    /// Draw a trailing ellipsis.
    pub trailing: bool,
    /// The entire match fits, including its surrounding grapheme boundaries.
    pub full_hit: bool,
}

/// Fit a nonempty UTF-8 byte range from [find] into 0..=8192 cells.
/// Text is limited to 1 MiB. The match takes priority over omission markers.
/// Render CRLF, CR and LF as one ↵ each and tab as ⇥.
///
/// ```
/// use tidal_kit::{find, Attrs, Style, Tidal};
/// let text = "abcde\tKſ\r\nuvwxy";
/// let mut ui = Tidal::new(8, 1)?;
/// if let Some(hit) = find(text, "ks")? {
///     let normal = Style::default();
///     let row = ui.draw_excerpt(ui.area(), text, hit, normal, normal.with(Attrs::BOLD))?;
///     assert_eq!(&text[row.hit], "Kſ");
///     assert_eq!(row.highlight, 3..5);
///     assert_eq!(ui.snapshot()?, "…e⇥Kſ↵u…");
/// }
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn excerpt(text: &str, hit: Range<usize>, limit: u32) -> Result<Excerpt> {
    check_abi()?;
    let len = excerpt_len(text, &hit)?;
    let mut out = ffi::ExcerptResult::default();
    // SAFETY: the bounded input and exclusive output live through the call.
    let ok = unsafe {
        ffi::tidal_excerpt(
            text.as_ptr(),
            len,
            hit.start as u32,
            hit.end as u32,
            limit,
            &mut out,
        )
    };
    excerpt_result(ok, out)
}

impl Tidal {
    /// Draw an [excerpt] on the first clipped row, leaving unused cells alone.
    /// An empty area returns the zero-column layout. Invalid styles or matches
    /// leave the screen unchanged.
    pub fn draw_excerpt(
        &mut self,
        area: Rect,
        text: &str,
        hit: Range<usize>,
        normal: Style,
        highlight: Style,
    ) -> Result<Excerpt> {
        let len = excerpt_len(text, &hit)?;
        let mut out = ffi::ExcerptResult::default();
        // SAFETY: exclusive context and output. All borrowed inputs live
        // through the call and no pointers are retained.
        let ok = unsafe {
            ffi::tidal_draw_excerpt(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                len,
                hit.start as u32,
                hit.end as u32,
                &normal,
                &highlight,
                &mut out,
            )
        };
        excerpt_result(ok, out)
    }
}

fn excerpt_len(text: &str, hit: &Range<usize>) -> Result<u32> {
    let len = super::size(text)?;
    if hit.is_empty() || hit.end > text.len() {
        return Err(Error::InvalidExcerpt);
    }
    Ok(len)
}

fn excerpt_result(ok: u32, out: ffi::ExcerptResult) -> Result<Excerpt> {
    if ok != 1 {
        return Err(Error::InvalidExcerpt);
    }
    Ok(Excerpt {
        source: out.start as usize..out.end as usize,
        hit: out.hit_start as usize..out.hit_end as usize,
        highlight: out.highlight_start..out.highlight_end,
        cells: out.cells,
        leading: out.leading != 0,
        trailing: out.trailing != 0,
        full_hit: out.full_hit != 0,
    })
}

/// Append-only labels packed once for repeated searches. A full query
/// scans the packed bytes in one native call using the rules of [find].
/// Labels may be empty or duplicated and may contain NULs and newlines.
/// Results refer to original, zero-based positions in insertion order.
///
/// Use this with a [crate::Field] and a [crate::VirtualList] for a changing
/// collection, or use [crate::Picker] for a fixed menu.
///
/// ```
/// use tidal_kit::FilterIndex;
/// let mut index = FilterIndex::from_labels(["CAFÉ", "Tea", "Café"])?;
/// let mut hits = [0; 2];
/// assert_eq!(index.filter_into("afé", &mut hits)?, 2);
/// assert_eq!(hits, [0, 2]);
/// index.push("café")?;
/// assert_eq!(index.filter("afé")?, [0, 2, 3]);
/// assert_eq!(index.filter_into("afé", &mut hits)?, 3); // total, even if truncated
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct FilterIndex {
    data: Vec<u8>,
    // offsets[i]..offsets[i+1] is the exact byte range for label i.
    offsets: Vec<u32>,
}

impl Default for FilterIndex {
    fn default() -> Self {
        Self {
            data: Vec::new(),
            offsets: vec![0],
        }
    }
}

impl FilterIndex {
    pub const MAX_LABELS: usize = 1 << 20;
    pub const MAX_BYTES: usize = 64 << 20;
    pub const MAX_QUERY_BYTES: usize = 512;

    pub fn new() -> Self {
        Self::default()
    }

    /// Copy an iterator of strings or byte slices into contiguous storage.
    pub fn from_labels(labels: impl IntoIterator<Item = impl AsRef<[u8]>>) -> Result<Self> {
        let mut index = Self::new();
        index.extend(labels)?;
        Ok(index)
    }

    pub fn len(&self) -> usize {
        self.offsets.len() - 1
    }

    pub fn is_empty(&self) -> bool {
        self.len() == 0
    }

    /// Discard all labels and retain capacity for a rebuild.
    pub fn clear(&mut self) {
        self.data.clear();
        self.offsets.truncate(1);
    }

    /// Append one label and return its stable position until [Self::clear].
    pub fn push(&mut self, label: impl AsRef<[u8]>) -> Result<usize> {
        let bytes = label.as_ref();
        let row = self.len();
        if row == Self::MAX_LABELS || bytes.len() > Self::MAX_BYTES - self.data.len() {
            return Err(Error::InvalidFilter);
        }
        self.offsets.try_reserve(1).map_err(|_| Error::Allocation)?;
        self.data
            .try_reserve(bytes.len())
            .map_err(|_| Error::Allocation)?;
        self.data.extend_from_slice(bytes);
        self.offsets.push(self.data.len() as u32);
        Ok(row)
    }

    /// Append a whole batch. On error all previous labels remain unchanged
    /// and no part of the batch is added.
    pub fn extend(&mut self, labels: impl IntoIterator<Item = impl AsRef<[u8]>>) -> Result<()> {
        let before = self.offsets.len();
        for label in labels {
            if let Err(error) = self.push(label) {
                self.offsets.truncate(before);
                self.data.truncate(self.offsets[before - 1] as usize);
                return Err(error);
            }
        }
        Ok(())
    }

    /// Borrow an original UTF-8 label. Returns None for a missing row or
    /// invalid UTF-8. Use [Self::get_bytes] to inspect arbitrary bytes.
    pub fn get(&self, index: usize) -> Option<&str> {
        std::str::from_utf8(self.get_bytes(index)?).ok()
    }

    pub fn get_bytes(&self, index: usize) -> Option<&[u8]> {
        let start = *self.offsets.get(index)? as usize;
        let end = *self.offsets.get(index + 1)? as usize;
        Some(&self.data[start..end])
    }

    /// Collect every matching row. Use [Self::filter_into] to reuse storage.
    pub fn filter(&self, query: &str) -> Result<Vec<u32>> {
        self.filter_from(query, 0)
    }

    /// Search only rows starting at `first`, returning original row IDs.
    /// Use the old label count as `first` after appending a batch. A changed
    /// query or a rebuilt index requires a full search.
    ///
    /// ```
    /// use tidal_kit::FilterIndex;
    /// let mut files = FilterIndex::from_labels(["main.rs", "notes"])?;
    /// let mut hits = files.filter(".rs")?;
    /// let first = files.len();
    /// files.extend(["README", "lib.rs"])?;
    /// hits.extend(files.filter_from(".rs", first)?);
    /// assert_eq!(hits, [0, 3]);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn filter_from(&self, query: &str, first: usize) -> Result<Vec<u32>> {
        let count = self.len().checked_sub(first).ok_or(Error::InvalidFilter)?;
        if query.len() > Self::MAX_QUERY_BYTES {
            return Err(Error::InvalidFilter);
        }
        let mut rows = Vec::new();
        rows.try_reserve_exact(count)
            .map_err(|_| Error::Allocation)?;
        rows.resize(count, 0);
        let total = self.filter_from_into(query, first, &mut rows)?;
        rows.truncate(total);
        Ok(rows)
    }

    /// Return the total number of matches and fill the first
    /// `min(total, rows.len())` slots with their indices. Further slots are
    /// untouched. Pass an empty slice to count only. No allocation.
    pub fn filter_into(&self, query: &str, rows: &mut [u32]) -> Result<usize> {
        self.filter_from_into(query, 0, rows)
    }

    /// Like [Self::filter_into], restricted to `first..self.len()`. Returns
    /// the number of matches in this suffix, even if only a prefix fits.
    /// IDs still index the original labels. Pass the unused tail of a results
    /// buffer to append to a previous search. Starting at the end returns
    /// zero. An index past the end returns [Error::InvalidFilter].
    pub fn filter_from_into(&self, query: &str, first: usize, rows: &mut [u32]) -> Result<usize> {
        if first > self.len() || query.len() > Self::MAX_QUERY_BYTES {
            return Err(Error::InvalidFilter);
        }
        check_abi()?;
        let count = self.len() - first;
        // SAFETY: the index contains len()+1 monotone boundaries spanning
        // data. All lengths fit u32 and rows is a separate writable slice.
        let total = unsafe {
            ffi::tidal_filter_from(
                self.data.as_ptr(),
                self.data.len() as u32,
                self.offsets.as_ptr(),
                self.len() as u32,
                first as u32,
                query.as_ptr(),
                query.len() as u32,
                rows.as_mut_ptr(),
                rows.len().min(count) as u32,
            )
        };
        if total as usize > count {
            Err(Error::InvalidFilter)
        } else {
            Ok(total as usize)
        }
    }
}
