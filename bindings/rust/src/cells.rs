//! Cell inspection, color scales, styled text and cursor placement.
use super::{check_abi, ffi, size, Attrs, Error, FilterIndex, Mode, Rect, Result, Style, Tidal};
use std::{ffi::c_void, ops::Range, ptr::NonNull};

/// Relative luminance contrast (1 to 21). Indexed output uses the renderer's
/// xterm palette. In monochrome the terminal chooses the colors, so returns None.
pub fn contrast_ratio(a: u32, b: u32, mode: Mode) -> Option<f64> {
    // SAFETY: only scalar RGB values and a valid mode cross the ABI.
    let ratio = unsafe { ffi::tidal_contrast_ratio(a, b, mode as u32) };
    (ratio != 0.0).then_some(ratio)
}

/// Choose the foreground with higher rendered contrast. Ties and monochrome
/// use dark. Check [contrast_ratio] if you need a minimum contrast.
pub fn ink(bg: u32, dark: u32, light: u32, mode: Mode) -> u32 {
    // SAFETY: only scalar RGB values and a valid mode cross the ABI.
    unsafe { ffi::tidal_color_ink(bg, dark, light, mode as u32) }
}

/// A color in cylindrical OKLab. Values are unbounded until conversion.
///
/// ```
/// use tidal_kit::{indexed_color, Oklch};
/// let mut accent = Oklch::from_rgb(0x69e1e5)?;
/// accent.h += 60.0;
/// accent.c = 0.8 * Oklch::max_chroma(accent.l, accent.h);
/// assert!(accent.in_gamut());
/// let rgb = accent.to_rgb();
/// let preview = indexed_color(rgb)?;
/// assert_eq!(indexed_color(preview.color)?, preview);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug, Default, Clone, Copy, PartialEq)]
pub struct Oklch {
    /// Lightness from 0 (black) to 1 (white).
    pub l: f64,
    /// Nonnegative chroma in OKLab units.
    pub c: f64,
    /// Hue in degrees, wrapping every 360 degrees.
    pub h: f64,
}

impl Oklch {
    /// Convert 24-bit sRGB. Gray has exactly zero chroma and hue.
    /// Values above `0xffffff` return [Error::InvalidRgb].
    pub fn from_rgb(rgb: u32) -> Result<Self> {
        check_abi()?;
        let mut out = [0.0; 3];
        // SAFETY: the native call writes three doubles and retains no pointer.
        if unsafe { ffi::tidal_oklch_from_rgb(rgb, out.as_mut_ptr()) } != 1 {
            return Err(Error::InvalidRgb);
        }
        let [l, c, h] = out;
        Ok(Self { l, c, h })
    }

    /// Map to 24-bit sRGB by reducing chroma as needed at fixed lightness
    /// and hue. Nonfinite components become zero, lightness is clamped to
    /// 0..=1, negative chroma becomes zero and hue wraps.
    pub fn to_rgb(self) -> u32 {
        // SAFETY: the native function accepts all scalar inputs.
        unsafe { ffi::tidal_oklch_to_rgb(self.l, self.c, self.h) }
    }

    /// Whether the color fits sRGB without adjustment, allowing for matrix
    /// rounding. Returns false for any nonfinite component.
    pub fn in_gamut(self) -> bool {
        // SAFETY: the native function accepts all scalar inputs.
        unsafe { ffi::tidal_oklch_in_gamut(self.l, self.c, self.h) == 1 }
    }

    /// End of the continuous sRGB range starting from neutral. Use this for
    /// a chroma slider. Near blue, larger values can re-enter the gamut,
    /// so check arbitrary colors with [Self::in_gamut]. Returns zero unless
    /// `0 < l < 1`. A nonfinite hue is treated as zero degrees.
    pub fn max_chroma(l: f64, h: f64) -> f64 {
        // SAFETY: the native function accepts all scalar inputs.
        unsafe { ffi::tidal_oklch_max_chroma(l, h) }
    }
}

/// The renderer's choice for [Mode::Indexed].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct IndexedColor {
    /// Xterm palette index, skipping configurable slots 0 through 15.
    pub index: u8,
    /// Standard sRGB value of that slot, packed as `0xRRGGBB`.
    pub color: u32,
}

/// Find the nearest standard xterm color by squared sRGB distance.
/// Ties choose the lower index. Values above `0xffffff` return [Error::InvalidRgb].
pub fn indexed_color(rgb: u32) -> Result<IndexedColor> {
    check_abi()?;
    let mut out = [0; 2];
    // SAFETY: the call writes two u32 values and retains no pointer.
    if unsafe { ffi::tidal_indexed_color(rgb, out.as_mut_ptr()) } != 1 {
        return Err(Error::InvalidRgb);
    }
    Ok(IndexedColor {
        index: out[0] as u8,
        color: out[1],
    })
}

/// Precompute 1..=65,536 colors from 1..=256 evenly spaced OKLab stops.
/// A single sample takes the first stop. Larger scales include both ends.
/// Store the resulting RGB table outside the draw loop.
///
/// ```
/// use tidal_kit::{color_scale, ink, Attrs, Rect, Style, Tidal, Wrap};
/// let heat = color_scale(&[0x14233a, 0xfaca62], 101)?;
/// let mut ui = Tidal::new(16, 3)?;
/// let bg = heat[82];
/// let style = Style::new(ink(bg, 0, 0xffffff, ui.mode()), bg).with(Attrs::BOLD);
/// ui.text(0, 0, "CPU 82%", style)?;
/// let details = "Last minute\nBuild queue busy\n3 jobs waiting";
/// ui.wrapped_text(Rect::new(0, 1, 16, 2), details, 1, Wrap::Word, Style::default())?;
/// assert_eq!(ui.snapshot()?.lines().nth(1), Some("Build queue busy"));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn color_scale(stops: &[u32], size: usize) -> Result<Vec<u32>> {
    if !(1..=256).contains(&stops.len()) || !(1..=65_536).contains(&size) {
        return Err(Error::InvalidColorScale);
    }
    check_abi()?;
    let mut out = Vec::new();
    out.try_reserve_exact(size).map_err(|_| Error::Allocation)?;
    out.resize(size, 0);
    // SAFETY: both lengths fit u32. The output is disjoint from the stops
    // and writable for exactly size entries. No references are retained.
    let ok = unsafe {
        ffi::tidal_color_scale(
            stops.as_ptr(),
            stops.len() as u32,
            out.as_mut_ptr(),
            size as u32,
        )
    };
    if ok == 1 {
        Ok(out)
    } else {
        Err(Error::InvalidColorScale)
    }
}

/// Where plain text and [crate::TextArea] can break long lines.
#[repr(u32)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum Wrap {
    /// Prefer ASCII spaces. Plain text discards spaces at soft breaks.
    /// Editors also break after tabs and preserve all source bytes.
    #[default]
    Word = 0,
    /// Break between display glyphs (grapheme clusters in editors),
    /// preserving indentation and spaces.
    Glyph = 1,
    /// Prefer word and East Asian breaks. Keep opening brackets with the
    /// following text and common closing punctuation with the preceding text
    /// when possible. Spaces follow the same rules as [Self::Word].
    Prose = 3,
}

/// Count wrapped rows of plain UTF-8 (up to 1 MiB) at width 0..=8192.
/// Pass None to measure all rows, or Some(n) to stop after n rows.
pub fn wrapped_height(text: &str, width: u32, max_rows: Option<u32>, wrap: Wrap) -> Result<u32> {
    if width > 8192 {
        return Err(Error::InvalidWrapWidth);
    }
    check_abi()?;
    let len = size(text)?;
    // SAFETY: the native reader borrows the checked UTF-8 slice only during this call.
    extent(unsafe {
        ffi::tidal_wrapped_height(
            text.as_ptr(),
            len,
            width,
            max_rows.unwrap_or(u32::MAX),
            wrap as u32,
        )
    })
}

/// A copy of one grid cell, including its glyph. No heap allocation.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Cell {
    /// 1 or 2 for the start of a glyph, 0 for its continuation column.
    pub width: u32,
    /// Original RGB and attributes, before indexed or monochrome conversion.
    pub style: Style,
    utf8: [u8; 40],
    len: u8,
}

impl Cell {
    /// Up to ten Unicode scalars. A wide glyph's second cell contains "".
    pub fn text(&self) -> &str {
        std::str::from_utf8(&self.utf8[..self.len as usize]).expect("encoded Unicode scalars")
    }
}

/// Which styling commands [Tidal::ansi_line] may apply to the base style.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum AnsiColors {
    /// Accept supported foreground, background and attribute changes.
    #[default]
    All = 0,
    /// Keep the base background and reverse flag. Other attributes may change.
    Foreground = 1,
    /// Ignore all source styling. Choose a trusted, readable base style.
    Plain = 2,
}

/// Options for one self-contained [Tidal::ansi_line].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct AnsiOptions {
    /// Initial style, also used after an SGR reset.
    pub style: Style,
    /// Columns to skip from the start of the source line.
    pub scroll: u32,
    /// Tab width in cells. Defaults to four. Zero means one.
    pub tab_stop: u8,
    pub colors: AnsiColors,
}

impl Default for AnsiOptions {
    fn default() -> Self {
        Self {
            style: Style::default(),
            scroll: 0,
            tab_stop: 4,
            colors: AnsiColors::All,
        }
    }
}

/// An owned log line with checkpoints for repeated horizontal scrolling.
/// Create it once per line and tab width. It can outlive any [Tidal] screen.
/// Use [Tidal::ansi_line] instead for one-off draws.
///
/// ```
/// use tidal_kit::{AnsiColors, IndexedAnsiLine, IndexedAnsiOptions, Tidal};
/// let line = IndexedAnsiLine::new("ok\t東\x1b[31m京\x1b[0m!", 4)?;
/// let hit = line.find("東京")?.unwrap();
/// assert_eq!(hit, 4..8);
/// let options = IndexedAnsiOptions {
///     colors: AnsiColors::Plain,
///     scroll: hit.start,
///     highlight: Some(hit),
///     ellipsis: true,
///     ..Default::default()
/// };
/// let mut ui = Tidal::new(4, 1)?;
/// ui.indexed_ansi_line(0, 0, 4, &line, &options)?;
/// assert_eq!(ui.snapshot()?, "東 …");
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug)]
pub struct IndexedAnsiLine {
    handle: NonNull<c_void>,
}

impl IndexedAnsiLine {
    /// Copy bytes up to the first LF, excluding it. The entire input must
    /// fit [crate::MAX_TEXT_BYTES]. As with [ansi_width], a zero tab stop
    /// means one column. Pass four to match [AnsiOptions] defaults.
    pub fn new(line: impl AsRef<[u8]>, tab_stop: u8) -> Result<Self> {
        let bytes = line.as_ref();
        let len = size(bytes)?;
        check_abi()?;
        // SAFETY: the input stays live until the native copy is complete.
        let ptr = unsafe { ffi::tidal_ansi_index_create(bytes.as_ptr(), len, tab_stop.into()) };
        Ok(Self {
            handle: NonNull::new(ptr).ok_or(Error::Allocation)?,
        })
    }

    /// Total display columns, before scrolling or clipping.
    pub fn width(&self) -> u32 {
        // SAFETY: this index remains live while borrowed.
        unsafe { ffi::tidal_ansi_index_width(self.handle.as_ptr()) }
    }

    /// Find the first visible literal match in unscrolled display columns.
    /// Uses Unicode simple case folding across SGR boundaries. Tabs match
    /// spaces, and a partial glyph match includes the whole glyph.
    /// An empty query returns None. The limit is 512 UTF-8 bytes.
    pub fn find(&self, query: &str) -> Result<Option<Range<u32>>> {
        self.find_with_options(query, AnsiFindOptions::default())
    }

    /// Like [Self::find], with optional case sensitivity and last-match selection.
    /// The result always runs from the left column to the exclusive right edge.
    pub fn find_with_options(
        &self,
        query: &str,
        options: AnsiFindOptions,
    ) -> Result<Option<Range<u32>>> {
        if query.len() > FilterIndex::MAX_QUERY_BYTES {
            return Err(Error::InvalidFilter);
        }
        let flags = u32::from(options.backward) | (u32::from(!options.case_sensitive) << 1);
        let mut hit = [0; 2];
        // SAFETY: live handle, bounded query and two distinct writable words.
        let status = unsafe {
            ffi::tidal_ansi_index_find_ex(
                self.handle.as_ptr(),
                query.as_ptr(),
                query.len() as u32,
                flags,
                &mut hit,
            )
        };
        match status {
            0 => Ok(None),
            1 => Ok(Some(hit[0]..hit[1])),
            _ => Err(Error::InvalidFilter),
        }
    }
}

impl Drop for IndexedAnsiLine {
    fn drop(&mut self) {
        // SAFETY: only this owner releases the index and its copy of the line.
        unsafe { ffi::tidal_ansi_index_destroy(self.handle.as_ptr()) }
    }
}

/// Settings for [IndexedAnsiLine::find_with_options]. Defaults match [IndexedAnsiLine::find].
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct AnsiFindOptions {
    /// Match exact text without Unicode simple case folding.
    pub case_sensitive: bool,
    /// Return the last match, including overlapping matches.
    pub backward: bool,
}

/// Draw settings for [Tidal::indexed_ansi_line]. The tab stop is fixed
/// when creating the index. Style, scroll and colors default as in [AnsiOptions].
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct IndexedAnsiOptions {
    pub style: Style,
    pub scroll: u32,
    pub colors: AnsiColors,
    /// Mark right clipping with an ellipsis in the last available cell.
    pub ellipsis: bool,
    /// Unscrolled columns, as returned by [IndexedAnsiLine::find].
    pub highlight: Option<Range<u32>>,
    /// Overrides SGR on the highlighted cells, including in plain mode.
    /// Defaults to swapping the base colors and clearing attributes.
    pub highlight_style: Option<Style>,
}

fn extent(n: u32) -> Result<u32> {
    if n == u32::MAX {
        Err(Error::Render)
    } else {
        Ok(n)
    }
}

/// Measure an ANSI line before clipping or scrolling, using [Tidal::ansi_line]'s
/// tab and control rules. Accepts strings and byte slices up to 1 MiB.
pub fn ansi_width(line: impl AsRef<[u8]>, tab_stop: u8) -> Result<u32> {
    check_abi()?;
    let bytes = line.as_ref();
    let len = size(bytes)?;
    // SAFETY: the bounded byte slice is borrowed only during the call.
    extent(unsafe { ffi::tidal_ansi_width(bytes.as_ptr(), len, tab_stop.into()) })
}

impl Tidal {
    /// Draw plain UTF-8 (up to 1 MiB) from a zero-based wrapped row.
    /// Wraps at the clipped width and returns visible rows including blank
    /// lines. Clear the area first to erase old content in unused cells.
    /// A glyph too wide for a row becomes an ellipsis.
    pub fn wrapped_text(
        &mut self,
        area: Rect,
        text: &str,
        first_row: u32,
        wrap: Wrap,
        style: Style,
    ) -> Result<u32> {
        let len = size(text)?;
        // SAFETY: the exclusive context, rectangle and bounded UTF-8 slice
        // stay valid for the entire call. No references are retained.
        extent(unsafe {
            ffi::tidal_wrapped_text(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                len,
                first_row,
                wrap as u32,
                style.fg,
                style.bg,
                style.attrs.0,
            )
        })
    }

    /// Draw one ANSI-styled log line from a string or bytes (up to 1 MiB).
    /// Returns columns painted. LF ends the line. A clipped half of a wide
    /// glyph becomes a styled space. The rest of the row is untouched.
    ///
    /// Only SGR styling reaches the grid. Terminal commands and hyperlink
    /// URIs are skipped. Styling can still hide or misrepresent text. For
    /// untrusted logs use [AnsiColors::Plain] and a trusted base style.
    ///
    /// ```
    /// use tidal_kit::{ansi_width, AnsiOptions, Attrs, Tidal};
    /// let mut ui = Tidal::new(16, 1)?;
    /// let line = "\x1b[1mOK\x1b[0m\t海";
    /// let options = AnsiOptions::default();
    /// assert_eq!(ansi_width(line, options.tab_stop)?, 6);
    /// assert_eq!(ui.ansi_line(0, 0, 16, line, options)?, 6);
    /// assert!(ui.cell_at(0, 0).unwrap().style.attrs.contains(Attrs::BOLD));
    /// assert_eq!(ui.cell_at(4, 0).unwrap().text(), "海");
    /// assert_eq!(ui.cell_at(5, 0).unwrap().width, 0);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn ansi_line(
        &mut self,
        x: u32,
        y: u32,
        max_cells: u32,
        line: impl AsRef<[u8]>,
        options: AnsiOptions,
    ) -> Result<u32> {
        let bytes = line.as_ref();
        let len = size(bytes)?;
        let Style { fg, bg, attrs } = options.style;
        // SAFETY: the exclusive context and bounded slice are live throughout.
        // The native reader retains no references to the input.
        extent(unsafe {
            ffi::tidal_ansi_line(
                self.ctx.as_ptr(),
                x,
                y,
                max_cells,
                bytes.as_ptr(),
                len,
                fg,
                bg,
                attrs.0,
                options.scroll,
                options.tab_stop.into(),
                options.colors as u32,
            )
        })
    }

    /// Draw a window of an indexed line. Returns the number of cells
    /// painted. Use [AnsiColors::Plain] with a trusted style for untrusted
    /// logs. Invalid colors or ranges return [Error::Render] without drawing.
    pub fn indexed_ansi_line(
        &mut self,
        x: u32,
        y: u32,
        max_cells: u32,
        line: &IndexedAnsiLine,
        options: &IndexedAnsiOptions,
    ) -> Result<u32> {
        let Style { fg, bg, attrs } = options.style;
        let mark = options.highlight_style.unwrap_or(Style::new(bg, fg));
        if (fg | bg | mark.fg | mark.bg) > 0xffffff {
            return Err(Error::Render);
        }
        let highlight = options
            .highlight
            .as_ref()
            .map(|r| [r.start, r.end, mark.fg, mark.bg, mark.attrs.0]);
        // SAFETY: the screen is exclusive and the index stays live. The
        // optional five-word highlight is read only during this call.
        extent(unsafe {
            ffi::tidal_ansi_index_draw(
                self.ctx.as_ptr(),
                line.handle.as_ptr(),
                x,
                y,
                max_cells,
                fg,
                bg,
                attrs.0,
                options.scroll,
                options.colors as u32,
                options.ellipsis.into(),
                highlight.as_ref().map_or(std::ptr::null(), |h| h),
            )
        })
    }

    /// Inspect a cell without rendering or affecting the next diff.
    /// Returns `None` outside the grid or at a pending high-resolution image.
    pub fn cell_at(&self, x: u32, y: u32) -> Option<Cell> {
        let mut out = [0; 14];
        // SAFETY: the native reader only inspects the live grid and borrows
        // exactly fourteen writable words for the duration of the call.
        if unsafe { ffi::tidal_cell_at(self.ctx.as_ptr(), x, y, &mut out) } != 1 {
            return None;
        }
        let [scalars @ .., width, fg, bg, attrs] = out.map(u32::from_le);
        let mut utf8 = [0; 40];
        let mut len = 0;
        for scalar in scalars {
            if scalar == 0 {
                break;
            }
            let ch = char::from_u32(scalar).unwrap_or(char::REPLACEMENT_CHARACTER);
            len += ch.encode_utf8(&mut utf8[len..]).len();
        }
        Some(Cell {
            width,
            style: Style::new(fg, bg).with(Attrs(attrs)),
            utf8,
            len: len as u8,
        })
    }

    /// Requested input position in absolute zero-based cells, if any.
    pub fn text_cursor(&self) -> Option<(u32, u32)> {
        let mut out = [0; 2];
        // SAFETY: the read-only query borrows two writable words.
        let ok = unsafe { ffi::tidal_text_cursor(self.ctx.as_ptr(), &mut out) };
        (ok == 1).then(|| (u32::from_le(out[0]), u32::from_le(out[1])))
    }

    /// Anchor text input at an absolute cell, or clear the request with `None`.
    /// [Self::clear] clears it too. Inline sessions honor only row zero.
    /// An out-of-bounds request returns [Error::InvalidCursor] without moving it.
    pub fn set_text_cursor(&mut self, cursor: Option<(u32, u32)>) -> Result<()> {
        let (x, y) = cursor.unwrap_or_default();
        // SAFETY: only scalars and the live exclusive handle are passed.
        if unsafe { ffi::tidal_set_text_cursor(self.ctx.as_ptr(), x, y, cursor.is_some().into()) }
            == 1
        {
            Ok(())
        } else {
            Err(Error::InvalidCursor)
        }
    }
}
