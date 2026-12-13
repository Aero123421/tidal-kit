//! Cell inspection, text input positioning and styled log lines.
use super::{check_abi, ffi, size, Attrs, Error, Result, Style, Tidal};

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

fn width(n: u32) -> Result<u32> {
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
    width(unsafe { ffi::tidal_ansi_width(bytes.as_ptr(), len, tab_stop.into()) })
}

impl Tidal {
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
        width(unsafe {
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
