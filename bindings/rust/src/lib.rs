//! A safe, std-only binding to Tidal Kit's Zig drawing and input engines.
//!
//! Run an [App] with [run_standalone] in a foreground CLI that owns its
//! signals, or use [run] when the host handles signals. For a custom renderer,
//! manage a [Tidal] screen yourself.
//! Enable the `pixels` feature for RGB24 drawing, PNG loading and Kitty encoding.
//! Coordinates start at zero. Colors use the low 24 bits, in RGB order.
//!
//! ```
//! use tidal_kit::{Tidal, Style};
//! let mut ui = Tidal::new(60, 8)?;
//! ui.clear(0x0b0e18);
//! assert_eq!(ui.text(2, 1, "海", Style::default())?, 2);
//! let frame = ui.render()?.to_owned();
//! assert!(!frame.is_empty());
//! assert!(ui.render()?.is_empty());
//! # Ok::<(), tidal_kit::Error>(())
//! ```
#![deny(unsafe_op_in_unsafe_fn)]

mod app;
mod canvas;
mod cells;
mod design;
mod diff;
mod document;
mod ffi;
mod field;
mod filter;
mod focus;
mod form;
mod grid;
mod hints;
mod input;
mod interaction;
mod layer;
mod motion;
mod palette;
#[cfg(feature = "pixels")]
mod paths;
#[cfg(feature = "pixels")]
mod pixel_ffi;
#[cfg(feature = "pixels")]
mod pixels;
mod scale;
mod session;
mod split;
mod testing;
mod trace;
#[cfg(feature = "pixels")]
mod viewport;
mod virtual_list;
mod widgets;
pub use app::{
    pick, pick_many, pick_many_standalone, pick_many_with_options, pick_many_with_waker,
    pick_standalone, pick_with_options, pick_with_waker, run, run_standalone,
    run_standalone_with_waker, run_with_waker, Action, App, ImageProtocol, MouseOptions,
    MousePixelMode, Options, TerminalOptions, Waker,
};
pub use canvas::{Canvas, StylePatch};
pub use cells::{
    ansi_width, color_scale, contrast_ratio, indexed_color, ink, wrapped_height, AnsiColors,
    AnsiFindOptions, AnsiOptions, Cell, IndexedAnsiLine, IndexedAnsiOptions, IndexedColor, Oklch,
    Wrap,
};
pub use design::{
    Density, DesignPart, DesignRole, DesignState, DesignSystem, RowLayout, StatusFact, StatusForm,
    StatusSlot, ThemePreset, Workspace, WorkspaceHeading, WorkspaceOptions, WorkspaceRow,
};
pub use diff::{DiffInfo, DiffRow, DiffRowKind, DiffView};
pub use document::{
    Document, DocumentHit, DocumentPosition, DocumentRange, DocumentRow, DocumentSpan,
};
pub use field::{Field, FieldResult, FieldState};
pub use filter::{excerpt, find, Excerpt, FilterIndex};
pub use focus::{
    place_popup, Caption, FocusRegion, FocusResult, FocusRouter, Popup, PopupAlign, PopupOptions,
    PopupPolicy, PopupSide,
};
pub use form::{layout_form_row, FormLayout, FormRow, FormStatus};
pub use grid::{
    DataGrid, GridEffect, GridFrame, GridOptions, GridOrder, GridSort, GridSpan, GridState,
};
pub use hints::{
    key_caption, layout_hints, measure_hint_bar, measure_hint_guide, GuidePosition, Hint,
    HintBarLayout, HintBarOptions, HintGuideLayout, HintGuideOptions, HintLayout, HintPlacement,
    HintSpan, HintStyle, HintVariant, Shortcut, ShortcutHints, Shortcuts,
};
pub use input::{Button, Event, Key, Modifiers, MouseKind, MousePixels, Parser};
pub use interaction::{Gesture, GestureResult, MapMode, PaneMap, Slider, SliderResult};
pub use layer::{Layer, LayerOptions};
pub use motion::{Bezier, FrameInfo, MotionSample, Transition};
pub use palette::{Command, CommandPalette, CommandResult};
#[cfg(feature = "pixels")]
pub use paths::{FillRule, PathBounds, PathCommand, PathNearest, Transform, VectorPath};
#[cfg(feature = "pixels")]
pub use pixels::{
    Gradient, GradientKind, GradientSpread, GradientStop, PixelCanvas, PixelError, PixelFont,
    PixelHintBarLayout, PixelRect, PixelSurface, PixelTrace, PixelTraceOptions, PngOptions,
    TextMetrics,
};
pub use scale::{Scale, SeriesPoint};
pub use session::{DrawFrame, Session, SessionOptions, SessionStep, StopHandle};
pub use split::{Axis, NarrowPane, Split, SplitLayout, SplitOptions};
use std::{
    ffi::c_void,
    fmt,
    io::{self, Write},
    marker::PhantomData,
    ops::{BitOr, BitOrAssign},
    ptr::NonNull,
    rc::Rc,
    slice,
};
pub use testing::{take_snapshot_size, TestScreen};
pub use trace::{Brush, BrushResult, TraceOptions, TracePlot};
#[cfg(feature = "pixels")]
pub use viewport::{ImageViewport, Sampling};
pub use virtual_list::{TileOptions, Tiles, VirtualList};
pub use widgets::{
    arrange, flow, Align, Arrangement, Bar, BarOptions, ButtonState, EditResult, Flow, FlowItem,
    MultiPickResult, MultiPicker, PickConfirmation, PickResult, Picker, Plot, SearchOptions,
    SubmissionState, TextArea, TextAreaState, Theme, Track, TrackSpec,
};

pub const MAX_TEXT_BYTES: usize = 1 << 20;
pub const MAX_RECORDS: usize = 16384;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum Error {
    WrongAbi,
    InvalidSize,
    InvalidCursor,
    InvalidColorScale,
    InvalidRgb,
    InvalidTheme,
    InvalidWrapWidth,
    InvalidImage,
    LayerCapture,
    Allocation,
    TextTooLong,
    BatchFull,
    BatchRejected,
    Render,
    UnsupportedMode,
    Parser,
    TerminalUnavailable,
    InvalidTerminalOptions,
    InvalidMouseReport,
    TerminalIo,
    Waker,
    InvalidInterval,
    InvalidMotion,
    InvalidFrameRequest,
    InvalidDraw,
    InvalidCommands,
    Diff,
    InvalidDocument,
    InvalidLabels,
    InvalidFilter,
    InvalidExcerpt,
    Field,
    InvalidLayout,
    InvalidTiles,
    InvalidSplit,
    InvalidSlider,
    InvalidGesture,
    InvalidFocus,
    InvalidPopup,
    InvalidGrid,
    InvalidHints,
    InvalidForm,
    GridBatchFull,
    InvalidBars,
    InvalidScale,
    InvalidTrace,
    TextArea,
    #[cfg(feature = "pixels")]
    Pixels(PixelError),
}
impl fmt::Display for Error {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            #[cfg(feature = "pixels")]
            Self::Pixels(err) => return err.fmt(f),
            Self::WrongAbi => "expected Tidal ABI 1",
            Self::InvalidSize => "expected axes of 1..8192 and at most 1,048,576 cells",
            Self::InvalidColorScale => "use 1..256 stops and 1..65536 samples",
            Self::InvalidRgb => "expected a 24-bit RGB color (0x000000..=0xffffff)",
            Self::InvalidTheme => {
                "expected 24-bit RGB colors and a background supporting the requested contrast"
            }
            Self::InvalidWrapWidth => "wrap width must be 0..8192 cells",
            Self::InvalidCursor => "text cursor must be inside the grid",
            Self::LayerCapture => {
                "cannot capture cells with a pending image or insufficient memory"
            }
            Self::InvalidImage => "invalid RGB24 image dimensions or byte count",
            Self::Allocation => "Tidal allocation failed",
            Self::TextTooLong => "text exceeds the 1 MiB UTF-8 limit",
            Self::BatchFull => "batch exceeds 16,384 records",
            Self::BatchRejected => "batch rejected before drawing",
            Self::Render => "Tidal rendering failed",
            Self::UnsupportedMode => "unsupported color mode",
            Self::Parser => "input parser initialization failed",
            Self::TerminalUnavailable => {
                "could not open a terminal (need exclusive TTY input and output)"
            }
            Self::Waker => "could not create or notify the application waker",
            Self::TerminalIo => "terminal I/O or restoration failed",
            Self::InvalidTerminalOptions => "unsupported terminal mode or invalid inline size",
            Self::InvalidMouseReport => "invalid mouse event or incompatible pixel report",
            Self::TextArea => "text area operation failed (check text and byte limit)",
            Self::Field => "field operation failed (check single-line text and byte limit)",
            Self::InvalidFilter => {
                "filter requires at most 1,048,576 labels, 64 MiB of data and a 512-byte query"
            }
            Self::InvalidExcerpt => {
                "expected a nonempty UTF-8 byte range, 0..8192 columns and valid excerpt styles"
            }
            Self::InvalidTrace => "invalid trace size, extent, style, sample range or brush input",
            Self::InvalidScale => "invalid axis endpoints, scale buffers or series ordering",
            Self::InvalidBars => "use up to 131,072 bars and select an existing index",
            Self::InvalidPopup => {
                "popup dimensions, gap and rectangle endpoints must be at most 8192"
            }
            Self::InvalidFocus => {
                "check focus capacity, unique nonzero IDs and omit modal regions when closed"
            }
            Self::InvalidHints => {
                "invalid shortcut key, caption, count, text length, index, style or dimensions"
            }
            Self::InvalidForm => "expected form dimensions of 0..8192 and at most 1 MiB of text",
            Self::InvalidGrid => "invalid grid dimensions, index, column options or layout",
            Self::GridBatchFull => "visible grid labels exceed 16 MiB",
            Self::InvalidSplit => "invalid split area, pane minimum, percentage or saved position",
            Self::InvalidSlider => "invalid slider range, value, page, geometry or pointer report",
            Self::InvalidGesture => "invalid gesture geometry or pointer report",
            Self::InvalidLayout => "check layout bounds, gaps and sizes (1..=64 items)",
            Self::InvalidTiles => "invalid tile bounds, dimensions, count or scroll index",
            Self::InvalidCommands => "invalid command fields or registry exceeds limits",
            Self::InvalidDocument => "invalid document offset, style, span or search limit",
            Self::Diff => "diff operation failed (check unified patch format and limits)",
            Self::InvalidLabels => {
                "invalid label count or index, NUL in a label, or label data exceeds the limit"
            }
            Self::InvalidInterval => "tick interval or poll timeout exceeds u32::MAX milliseconds",
            Self::InvalidDraw => "present the original surface once per draw without resizing it",
            Self::InvalidMotion => "invalid timing curve, value, progress, time or duration",
            Self::InvalidFrameRequest => "request 1..=240 fps during an app draw",
        })
    }
}
impl std::error::Error for Error {}
pub type Result<T> = std::result::Result<T, Error>;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
#[repr(transparent)]
pub struct Attrs(u32);
impl Attrs {
    pub const BOLD: Self = Self(1);
    pub const DIM: Self = Self(2);
    pub const ITALIC: Self = Self(4);
    pub const UNDERLINE: Self = Self(8);
    pub const REVERSE: Self = Self(16);
    pub const STRIKE: Self = Self(32);

    /// True when all the requested attributes are present.
    pub const fn contains(self, attrs: Self) -> bool {
        self.0 & attrs.0 == attrs.0
    }
}
impl BitOr for Attrs {
    type Output = Self;
    fn bitor(self, rhs: Self) -> Self {
        Self(self.0 | rhs.0)
    }
}
impl BitOrAssign for Attrs {
    fn bitor_assign(&mut self, rhs: Self) {
        self.0 |= rhs.0;
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(C)]
pub struct Style {
    pub fg: u32,
    pub bg: u32,
    pub attrs: Attrs,
}
impl Style {
    pub const fn new(fg: u32, bg: u32) -> Self {
        Self {
            fg,
            bg,
            attrs: Attrs(0),
        }
    }
    pub const fn with(mut self, attrs: Attrs) -> Self {
        self.attrs = attrs;
        self
    }
}
impl Default for Style {
    fn default() -> Self {
        Self::new(0xf2f1fc, 0x0b0e18)
    }
}

#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Rect {
    pub x: u32,
    pub y: u32,
    pub w: u32,
    pub h: u32,
}
impl Rect {
    pub const fn new(x: u32, y: u32, w: u32, h: u32) -> Self {
        Self { x, y, w, h }
    }
}

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Mode {
    Rgb = 0,
    Indexed = 1,
    Mono = 2,
}

/// Options for [Tidal::snapshot_svg] and [TestScreen::snapshot_svg].
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct SvgOptions {
    /// Draw Braille dots as vector circles instead of using the viewer's font.
    pub vector_dots: bool,
}

/// Standard output stream for an output-only status.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum LiveStream {
    Stdout = 1,
    Stderr = 2,
}

impl LiveStream {
    /// Return usable (columns, rows) for VT status output, with one column
    /// already reserved for wrapping. Recheck before each refresh and clamp
    /// to the grid limits. Use [LiveMode::Plain] on `None`, including pipes,
    /// unknown sizes, `TERM=dumb` or Windows consoles without VT processing.
    /// This checks only the selected stream and changes no terminal modes.
    pub fn size(self) -> Option<(u32, u32)> {
        let mut wh = [0; 2];
        // SAFETY: the call can write exactly two u32s and retains no pointer.
        let ok = unsafe { ffi::tidal_live_size(self as u32, &mut wh) };
        (ok == 1).then_some((wh[0], wh[1]))
    }
}

/// One output-only status operation for [Tidal::render_live].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Live<'a> {
    /// Paint the current grid or just its changes. Silent in plain mode.
    Update,
    /// Append a sanitized line (up to [MAX_TEXT_BYTES]) above any active status.
    Log(&'a str),
    /// Commit the current grid and leave the cursor on a fresh line.
    Finish,
    /// Erase the active block. Silent in plain mode.
    Clear,
}

/// Output format for [Tidal::render_live], independent of the color [Mode].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LiveMode {
    /// Relative VT output on a terminal that supports cursor movement.
    Tty,
    /// Logs and final rows only, each terminated by LF. No terminal escapes.
    Plain,
}

enum Render<'a> {
    Screen,
    Inline,
    Live(Live<'a>, LiveMode),
}

/// How [Tidal::measure_image] determined the target size for this frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PaneKind {
    /// Cell rendering, including monochrome screens and headless tests.
    Cells,
    /// A graphics pane estimated at 8 × 16 pixels per cell.
    Estimated,
    /// A graphics pane sized from reported cell dimensions or a Sixel override.
    Measured,
}

/// Pixel dimensions for the visible part of an image pane. Use the raster
/// dimensions for allocation. The target dimensions can be much larger.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ImageMetrics {
    /// Target width in pixels.
    pub width: u32,
    /// Target height in pixels.
    pub height: u32,
    /// Recommended source width for a generated bitmap.
    pub raster_width: u32,
    /// Recommended source height for a generated bitmap.
    pub raster_height: u32,
    pub kind: PaneKind,
}

/// Scaling inside a cell rectangle after clipping it to the screen.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ImageFit {
    /// Preserve aspect ratio, centering the whole image on the background.
    #[default]
    Contain = 0,
    /// Fill the rectangle without preserving aspect ratio.
    Stretch = 1,
    /// Preserve aspect ratio and crop the image to fill the rectangle.
    Cover = 2,
}

/// Cell representation used by [Tidal::draw_rgb].
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum ImageMode {
    /// Area-filter the image into four regions per cell.
    #[default]
    Quadrants = 0,
    /// Sample two colors per cell with an upper half block.
    Half = 1,
    /// Use a brightness ramp of ASCII characters.
    Mono = 2,
}

/// Options for [Tidal::draw_rgb]. Defaults to centered quadrants on black.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct ImageOptions {
    pub fit: ImageFit,
    pub mode: ImageMode,
    /// RGB color used for letterboxing.
    pub background: u32,
}

fn check_size(w: u32, h: u32) -> Result<()> {
    if w == 0 || h == 0 || w > 8192 || h > 8192 || w * h > 1 << 20 {
        Err(Error::InvalidSize)
    } else {
        Ok(())
    }
}

fn check_abi() -> Result<()> {
    // SAFETY: a parameterless query of the linked library.
    if unsafe { ffi::tidal_version() } == 1 {
        Ok(())
    } else {
        Err(Error::WrongAbi)
    }
}

fn size(text: impl AsRef<[u8]>) -> Result<u32> {
    let text = text.as_ref();
    if text.len() > MAX_TEXT_BYTES {
        Err(Error::TextTooLong)
    } else {
        Ok(text.len() as u32)
    }
}

fn permille(value: f32) -> u32 {
    // Rust float-to-int conversion maps NaN to zero.
    (value.clamp(0.0, 1.0) * 1000.0).round() as u32
}

/// Borrowed editing units from [graphemes]. The iterator owns a compact
/// index of byte offsets. Each slice borrows the original string directly.
#[derive(Debug)]
pub struct Graphemes<'a> {
    text: &'a str,
    start: u32,
    ends: std::vec::IntoIter<u32>,
}

impl<'a> Iterator for Graphemes<'a> {
    type Item = &'a str;

    fn next(&mut self) -> Option<Self::Item> {
        let end = self.ends.next()?;
        let start = std::mem::replace(&mut self.start, end);
        Some(&self.text[start as usize..end as usize])
    }

    fn size_hint(&self) -> (usize, Option<usize>) {
        self.ends.size_hint()
    }

    fn count(self) -> usize {
        self.ends.len()
    }
}

impl DoubleEndedIterator for Graphemes<'_> {
    fn next_back(&mut self) -> Option<Self::Item> {
        let end = self.ends.next_back()?;
        let start = self.ends.as_slice().last().copied().unwrap_or(self.start);
        Some(&self.text[start as usize..end as usize])
    }
}

impl ExactSizeIterator for Graphemes<'_> {}
impl std::iter::FusedIterator for Graphemes<'_> {}

/// Split up to 1 MiB of UTF-8 into Unicode 17 extended grapheme clusters
/// (UAX #29), preserving the exact spelling. Counts editing units for
/// [Field] and [TextArea]. Use [measure] for terminal columns.
///
/// ```
/// use tidal_kit::{graphemes, measure};
/// let mut units = graphemes("क्षि\r\n海")?;
/// assert_eq!(units.len(), 3);
/// assert_eq!(units.next(), Some("क्षि"));
/// assert_eq!(measure(units.next_back().unwrap())?, 2);
/// assert_eq!(units.next(), Some("\r\n"));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn graphemes(text: &str) -> Result<Graphemes<'_>> {
    let len = size(text)?;
    check_abi()?;
    let mut ends = Vec::new();
    if len != 0 {
        // A UTF-8 scalar contributes at most one boundary. Use this upper
        // bound to segment in one native pass, at most 4 MiB of offsets.
        let capacity = text.chars().count();
        ends.try_reserve_exact(capacity)
            .map_err(|_| Error::Allocation)?;
        ends.resize(capacity, 0);
        // SAFETY: the input and initialized output are distinct and both
        // bounded by len. The native routine retains neither pointer.
        let n = unsafe {
            ffi::tidal_grapheme_ends(text.as_ptr(), len, ends.as_mut_ptr(), capacity as u32)
        };
        if n as usize > capacity {
            return Err(Error::WrongAbi);
        }
        ends.truncate(n as usize);
        let mut prev = 0;
        for &end in &ends {
            if end <= prev || !text.is_char_boundary(end as usize) {
                return Err(Error::WrongAbi);
            }
            prev = end;
        }
        if prev != len {
            return Err(Error::WrongAbi);
        }
    }
    Ok(Graphemes {
        text,
        start: 0,
        ends: ends.into_iter(),
    })
}

/// Measure display columns with the same Unicode policy as the renderer.
pub fn measure(text: &str) -> Result<u32> {
    check_abi()?;
    let len = size(text)?;
    // SAFETY: text is a live immutable slice. The native call does not retain it.
    Ok(unsafe { ffi::tidal_width(text.as_ptr(), len) })
}

/// Like [measure], stopping before the first glyph that would cross
/// `limit` display columns. For example, `fitted_width("A海", 2)?` is 1.
pub fn fitted_width(text: &str, limit: u32) -> Result<u32> {
    check_abi()?;
    let len = size(text)?;
    // SAFETY: the bounded UTF-8 slice lives through the read-only call.
    Ok(unsafe { ffi::tidal_fitted_width(text.as_ptr(), len, limit) })
}

/// A borrowed prefix ending at both a grapheme and a display glyph boundary.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct TextFit<'a> {
    pub prefix: &'a str,
    /// Display columns used by the prefix alone.
    pub cells: u32,
    /// True if any input was omitted.
    pub clipped: bool,
}

/// Fit one line of up to [MAX_TEXT_BYTES] bytes into `limit` columns.
/// Set `reserve_ellipsis` to leave one column for a marker only on overflow.
/// The caller can draw the marker when `clipped` and `limit > 0`.
///
/// ```
/// use tidal_kit::fit_text;
/// let fit = fit_text("海岸", 3, true)?;
/// assert_eq!((fit.prefix, fit.cells, fit.clipped), ("海", 2, true));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn fit_text(text: &str, limit: u32, reserve_ellipsis: bool) -> Result<TextFit<'_>> {
    check_abi()?;
    let len = size(text)?;
    let mut out = ffi::TextFit::default();
    // SAFETY: text stays live and out is exclusive. The call retains neither pointer.
    let ok = unsafe {
        ffi::tidal_fit_text(text.as_ptr(), len, limit, reserve_ellipsis.into(), &mut out)
    };
    if ok != 1 || out.cells > limit {
        return Err(Error::WrongAbi);
    }
    let prefix = text.get(..out.bytes as usize).ok_or(Error::WrongAbi)?;
    Ok(TextFit {
        prefix,
        cells: out.cells,
        clipped: out.bytes < len,
    })
}

/// An exclusive native screen. Rust's borrow checker prevents concurrent
/// drawing or destruction while a frame is in use. No Clone, Send or Sync.
///
/// ```compile_fail
/// fn sendable<T: Send>() {}
/// sendable::<tidal_kit::Tidal>();
/// ```
pub struct Tidal {
    ctx: NonNull<c_void>,
    width: u32,
    height: u32,
    revision: usize,
    // Created lazily for lists. A weak reference never keeps the grid alive.
    list_surface: Option<std::sync::Arc<()>>,
    mode: Mode,
    manual_clock: Option<testing::ManualClock>,
    _single_owner: PhantomData<Rc<()>>,
}
impl Drop for Tidal {
    fn drop(&mut self) {
        // SAFETY: this is the sole owner, and no frame can still borrow it.
        unsafe { ffi::tidal_destroy(self.ctx.as_ptr()) }
    }
}

impl Tidal {
    // A callback can resize back to the original dimensions or even
    // replace the surface. Neither operation preserves its painted cells.
    fn next_revision() -> usize {
        use std::sync::atomic::{AtomicUsize, Ordering};
        static NEXT: AtomicUsize = AtomicUsize::new(0);
        NEXT.fetch_add(1, Ordering::Relaxed)
    }

    pub fn new(width: u32, height: u32) -> Result<Self> {
        check_size(width, height)?;
        check_abi()?;
        // SAFETY: dimensions are validated and a null result is handled.
        let ctx =
            NonNull::new(unsafe { ffi::tidal_create(width, height) }).ok_or(Error::Allocation)?;
        Ok(Self {
            ctx,
            width,
            height,
            revision: Self::next_revision(),
            list_surface: None,
            mode: Mode::Rgb,
            manual_clock: None,
            _single_owner: PhantomData,
        })
    }

    pub fn width(&self) -> u32 {
        self.width
    }
    pub fn height(&self) -> u32 {
        self.height
    }

    /// A changed size creates a blank grid. Failure keeps the previous grid.
    pub fn resize(&mut self, width: u32, height: u32) -> Result<()> {
        check_size(width, height)?;
        if (width, height) == (self.width, self.height) {
            return Ok(());
        }
        // SAFETY: exclusive access to a live context.
        if unsafe { ffi::tidal_resize(self.ctx.as_ptr(), width, height) } != 1 {
            return Err(Error::Allocation);
        }
        self.width = width;
        self.height = height;
        self.revision = Self::next_revision();
        self.list_surface = None;
        Ok(())
    }
    /// Current output mode for [ink] and [contrast_ratio]. A new surface
    /// starts in RGB. [run] also applies the terminal's color policy.
    pub fn mode(&self) -> Mode {
        self.mode
    }
    pub fn set_mode(&mut self, mode: Mode) -> Result<()> {
        // SAFETY: the enum discriminants match the public ABI.
        if unsafe { ffi::tidal_set_mode(self.ctx.as_ptr(), mode as u32) } == 1 {
            self.mode = mode;
            Ok(())
        } else {
            Err(Error::UnsupportedMode)
        }
    }
    pub fn clear(&mut self, bg: u32) {
        // SAFETY: only scalar values and the exclusively held handle are passed.
        unsafe { ffi::tidal_clear(self.ctx.as_ptr(), bg) }
    }
    /// Measure an image pane after clipping, or return None if nothing is visible.
    /// Query just before drawing in [App::draw]. This leaves the frame untouched.
    ///
    /// Cell output uses a nominal 8 × 16 target and 4 × 8 source samples per cell.
    /// Graphics output starts at the target resolution. In both cases the
    /// recommended raster preserves the aspect ratio within 4096 pixels per
    /// axis and 1,048,576 pixels total. Use [ImageFit::Stretch] to fill the pane.
    /// The final presentation can still fall back to cells.
    ///
    /// ```
    /// use tidal_kit::{PaneKind, Rect, Tidal};
    /// let ui = Tidal::new(12, 6)?;
    /// let pane = ui.measure_image(Rect::new(2, 1, 11, 3)).unwrap();
    /// assert_eq!(pane.kind, PaneKind::Cells);
    /// assert_eq!((pane.width, pane.height), (80, 48));
    /// assert_eq!((pane.raster_width, pane.raster_height), (40, 24));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn measure_image(&self, area: Rect) -> Option<ImageMetrics> {
        let mut m = ffi::ImageMetrics::default();
        // SAFETY: this query only reads the live context. The separate native
        // output lives through the call and neither pointer is retained.
        let ok = unsafe {
            ffi::tidal_measure_image(self.ctx.as_ptr(), area.x, area.y, area.w, area.h, &mut m)
        };
        if ok != 1 {
            return None;
        }
        Some(ImageMetrics {
            width: m.width,
            height: m.height,
            raster_width: m.raster_width,
            raster_height: m.raster_height,
            kind: match m.kind {
                0 => PaneKind::Cells,
                1 => PaneKind::Estimated,
                2 => PaneKind::Measured,
                _ => return None,
            },
        })
    }

    /// Place tightly packed RGB24 bytes in a cell rectangle without terminal I/O.
    /// In [App::draw], [App::image_protocol] can opt into native image panes.
    /// The input is borrowed only during this call. Standalone [Self::render]
    /// resolves pending panes to cells. Snapshots preview them without removal.
    ///
    /// Supply exactly `3 * width * height` bytes in row order. Each source axis
    /// must be 1..=8192, with at most 16,777,216 pixels. The destination is
    /// clipped before fitting. A monochrome screen always uses the brightness
    /// ramp. Draw labels afterwards. When running an [App], let the runtime
    /// present the frame.
    ///
    /// ```
    /// use tidal_kit::{ImageOptions, Tidal};
    /// let mut ui = Tidal::new(12, 3)?;
    /// ui.draw_rgb(ui.area(), &[255, 0, 0, 0, 0, 255], 2, 1, ImageOptions::default())?;
    /// assert!(!ui.render()?.is_empty());
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn draw_rgb(
        &mut self,
        area: Rect,
        rgb: &[u8],
        width: u32,
        height: u32,
        options: ImageOptions,
    ) -> Result<()> {
        let len = u32::try_from(rgb.len()).map_err(|_| Error::InvalidImage)?;
        // SAFETY: rgb remains readable for exactly len bytes. The native call
        // validates dimensions and length before sampling and retains no pointer.
        let ok = unsafe {
            ffi::tidal_draw_rgb(
                self.ctx.as_ptr(),
                area.x,
                area.y,
                area.w,
                area.h,
                rgb.as_ptr(),
                len,
                width,
                height,
                options.fit as u32,
                options.mode as u32,
                options.background,
            )
        };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::InvalidImage)
        }
    }

    pub fn fill(&mut self, r: Rect, ch: char, s: Style) {
        // SAFETY: char is a valid scalar, and clipping is performed in Zig.
        unsafe {
            ffi::tidal_fill(
                self.ctx.as_ptr(),
                r.x,
                r.y,
                r.w,
                r.h,
                ch as u32,
                s.fg,
                s.bg,
                s.attrs.0,
            )
        }
    }
    pub fn panel(&mut self, r: Rect, s: Style) {
        // SAFETY: the native panel is clipped, and the context is exclusively held.
        unsafe { ffi::tidal_panel(self.ctx.as_ptr(), r.x, r.y, r.w, r.h, s.fg, s.bg) }
    }
    /// Draw a single line and return its display width.
    pub fn text(&mut self, x: u32, y: u32, text: &str, s: Style) -> Result<u32> {
        self.text_clipped(x, y, self.width, text, s)
    }
    pub fn text_clipped(
        &mut self,
        x: u32,
        y: u32,
        columns: u32,
        text: &str,
        s: Style,
    ) -> Result<u32> {
        let n = size(text)?;
        // SAFETY: Zig reads at most n bytes during this synchronous call.
        Ok(unsafe {
            ffi::tidal_text(
                self.ctx.as_ptr(),
                x,
                y,
                columns,
                text.as_ptr(),
                n,
                s.fg,
                s.bg,
                s.attrs.0,
            )
        })
    }
    /// One terminal cell contains a 2 by 4 grid of Braille dots.
    pub fn line(&mut self, a: (u32, u32), b: (u32, u32), fg: u32) {
        // SAFETY: integer coordinates are clipped by the native library.
        unsafe { ffi::tidal_line(self.ctx.as_ptr(), a.0, a.1, b.0, b.1, fg) }
    }
    /// Fraction clamped to 0..1. NaN displays as zero.
    pub fn progress(&mut self, x: u32, y: u32, width: u32, value: f32, s: Style) {
        // SAFETY: the native call accepts scalar arguments and a live handle.
        unsafe { ffi::tidal_progress(self.ctx.as_ptr(), x, y, width, permille(value), s.fg, s.bg) }
    }

    /// Submit a reusable, validated batch in one call.
    pub fn submit(&mut self, batch: &Batch) -> Result<()> {
        // SAFETY: records contain exactly 9 little-endian u32 words each.
        // Both buffers are immutable, disjoint from ctx and bounded by Batch.
        let ok = unsafe {
            ffi::tidal_batch(
                self.ctx.as_ptr(),
                batch.records.as_ptr().cast(),
                batch.len() as u32,
                batch.strings.as_ptr(),
                batch.strings.len() as u32,
            )
        };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::BatchRejected)
        }
    }

    /// Request a full repaint after losing a frame or switching outputs.
    pub fn invalidate(&mut self) {
        // SAFETY: exclusive access to a live context.
        unsafe { ffi::tidal_invalidate(self.ctx.as_ptr()) }
    }

    /// Copy the current grid as plain UTF-8, retaining spaces and separating
    /// rows with LF. Previews pending images as cells without consuming
    /// queued graphics or changing the next ANSI diff.
    pub fn snapshot(&self) -> Result<String> {
        self.copy_snapshot(None)
    }

    /// Export an owned SVG of the grid in its active color mode, at 10 × 20
    /// units per cell. The viewer supplies text fonts. Like [Self::snapshot],
    /// this preserves queued graphics and the next ANSI diff. Outputs larger
    /// than 64 MiB return [Error::Render].
    pub fn snapshot_svg(&self, options: SvgOptions) -> Result<String> {
        self.copy_snapshot(Some(options))
    }

    fn copy_snapshot(&self, svg: Option<SvgOptions>) -> Result<String> {
        let ctx = self.ctx.as_ptr();
        // Plain text holds ten UTF-8 scalars per cell and LF between rows.
        let limit = if svg.is_some() {
            64 << 20
        } else {
            self.width * self.height * 40 + self.height - 1
        };
        let copy = |dest: &mut [u8]| {
            let ptr = if dest.is_empty() {
                std::ptr::null_mut()
            } else {
                dest.as_mut_ptr()
            };
            let cap = dest.len() as u32;
            // SAFETY: query with null, 0 or supply exactly cap writable bytes.
            // Both calls borrow the same live context and retain no pointer.
            unsafe {
                match svg {
                    Some(opts) => ffi::tidal_snapshot_svg(ctx, opts.vector_dots.into(), ptr, cap),
                    None => ffi::tidal_snapshot(ctx, ptr, cap),
                }
            }
        };
        let n = copy(&mut []);
        if n == 0 || n > limit {
            return Err(Error::Render);
        }
        let mut bytes = Vec::new();
        bytes
            .try_reserve_exact(n as usize)
            .map_err(|_| Error::Allocation)?;
        bytes.resize(n as usize, 0);
        if copy(&mut bytes) != n {
            return Err(Error::Render);
        }
        String::from_utf8(bytes).map_err(|_| Error::Render)
    }

    /// Commit the diff and borrow its bytes. Unchanged frames are empty.
    /// Copy with .to_owned() if the bytes need to outlive this borrow.
    ///
    /// ```compile_fail
    /// let mut ui = tidal_kit::Tidal::new(12, 2).unwrap();
    /// let frame = ui.render().unwrap();
    /// ui.resize(20, 2).unwrap();
    /// println!("{:?}", frame);
    /// ```
    pub fn render(&mut self) -> Result<&[u8]> {
        self.render_frame(Render::Screen)
    }

    /// Borrow relative VT output for a prompt on a fresh line. Disable
    /// wrapping and reserve the display from that line down. A complete
    /// frame returns to the first row. Use TerminalOptions::inline_rows
    /// instead when Tidal owns the terminal.
    pub fn render_inline(&mut self) -> Result<&[u8]> {
        self.render_frame(Render::Inline)
    }

    /// Commit a status operation and borrow its bytes without opening a terminal.
    /// Use one ordered stream. For VT output, start on a fresh line, reserve the
    /// display below it, fit the visible rows and leave the last column unused.
    /// [Live::Clear] or [Live::Finish] ends the block. Plain output leaves the
    /// VT state untouched and trims trailing ASCII spaces from final rows.
    pub fn render_live(&mut self, action: Live<'_>, mode: LiveMode) -> Result<&[u8]> {
        self.render_frame(Render::Live(action, mode))
    }

    fn render_frame(&mut self, render: Render<'_>) -> Result<&[u8]> {
        // SAFETY: ctx is exclusively owned. The native ABI returns a byte
        // count, zero, or UINT32_MAX on error. Log text is borrowed only for
        // this call and size checks its byte length before conversion.
        let n = unsafe {
            let ctx = self.ctx.as_ptr();
            match render {
                Render::Screen => ffi::tidal_render(ctx),
                Render::Inline => ffi::tidal_render_inline(ctx),
                Render::Live(action, mode) => {
                    let (code, text) = match action {
                        Live::Update => (0, ""),
                        Live::Log(line) => (1, line),
                        Live::Finish => (2, ""),
                        Live::Clear => (3, ""),
                    };
                    let plain = u32::from(mode == LiveMode::Plain);
                    ffi::tidal_render_live(ctx, code, plain, text.as_ptr(), size(text)?)
                }
            }
        };
        if n == 0 {
            return Ok(&[]);
        }
        if n == u32::MAX || u64::from(n) > isize::MAX as u64 {
            self.invalidate();
            return Err(Error::Render);
        }
        // SAFETY: the prior render succeeded and the context is still live.
        let ptr = unsafe { ffi::tidal_output(self.ctx.as_ptr()) };
        if ptr.is_null() {
            self.invalidate();
            return Err(Error::Render);
        }
        // SAFETY: the ABI guarantees n initialized contiguous bytes valid until
        // the next render/resize/destroy. The returned slice borrows &mut self,
        // so none of those operations is possible while it remains borrowed.
        Ok(unsafe { slice::from_raw_parts(ptr, n as usize) })
    }

    /// Commit and write without flushing. A failed write invalidates the
    /// diff baseline. Call invalidate yourself if an outer flush fails.
    pub fn present<W: Write + ?Sized>(&mut self, out: &mut W) -> io::Result<usize> {
        self.present_frame(out, Render::Screen)
    }

    /// Write a relative frame without flushing. If a write fails, reestablish
    /// a fresh starting line before retrying. See [Self::render_inline].
    pub fn present_inline<W: Write + ?Sized>(&mut self, out: &mut W) -> io::Result<usize> {
        self.present_frame(out, Render::Inline)
    }

    /// Write [Self::render_live] output without flushing and return its byte
    /// count. A write failure invalidates the diff. If your flush fails, call
    /// [Self::invalidate]. Restart VT output on a fresh line after either error.
    pub fn present_live<W: Write + ?Sized>(
        &mut self,
        out: &mut W,
        action: Live<'_>,
        mode: LiveMode,
    ) -> io::Result<usize> {
        self.present_frame(out, Render::Live(action, mode))
    }

    fn present_frame<W: Write + ?Sized>(
        &mut self,
        out: &mut W,
        render: Render<'_>,
    ) -> io::Result<usize> {
        let data = self.render_frame(render).map_err(io::Error::other)?;
        let len = data.len();
        if let Err(e) = out.write_all(data) {
            self.invalidate();
            return Err(e);
        }
        Ok(len)
    }
}

/// Retained-capacity command storage. A batch never borrows drawing input.
#[derive(Default)]
pub struct Batch {
    records: Vec<[u32; 9]>,
    strings: Vec<u8>,
}

impl Batch {
    pub fn new() -> Self {
        Self::default()
    }
    pub fn len(&self) -> usize {
        self.records.len()
    }
    pub fn is_empty(&self) -> bool {
        self.records.is_empty()
    }
    pub fn clear(&mut self) {
        self.records.clear();
        self.strings.clear();
    }

    fn record(&mut self, op: u32, r: Rect, value: u32, s: Style) -> Result<()> {
        if self.len() == MAX_RECORDS {
            return Err(Error::BatchFull);
        }
        self.records.try_reserve(1).map_err(|_| Error::Allocation)?;
        self.records
            .push([op, r.x, r.y, r.w, r.h, value, s.fg, s.bg, s.attrs.0].map(u32::to_le));
        Ok(())
    }

    pub fn fill(&mut self, r: Rect, ch: char, s: Style) -> Result<()> {
        self.record(1, r, ch as u32, s)
    }
    pub fn text(&mut self, x: u32, y: u32, max_columns: u32, text: &str, s: Style) -> Result<()> {
        let n = size(text)?;
        let start = self.strings.len();
        if text.len() > MAX_TEXT_BYTES - start {
            return Err(Error::TextTooLong);
        }
        self.strings
            .try_reserve(text.len())
            .map_err(|_| Error::Allocation)?;
        self.record(2, Rect::new(x, y, max_columns, n), start as u32, s)?;
        self.strings.extend_from_slice(text.as_bytes());
        Ok(())
    }
    pub fn line(&mut self, a: (u32, u32), b: (u32, u32), fg: u32) -> Result<()> {
        self.record(3, Rect::new(a.0, a.1, b.0, b.1), 0, Style::new(fg, 0))
    }
    pub fn progress(&mut self, x: u32, y: u32, width: u32, value: f32, s: Style) -> Result<()> {
        self.record(4, Rect::new(x, y, width, 1), permille(value), s)
    }
}
