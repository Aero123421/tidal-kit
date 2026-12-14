//! Optional RGB drawing. See include/tidal_pixels.h for the underlying ABI.
use crate::{
    hints, pixel_ffi as ffi, viewport, Error, Hint, HintBarLayout, HintBarOptions, ImageOptions,
    ImageViewport, Rect, Result, Sampling, Tidal,
};
use std::{ffi::c_void, fmt, ptr::NonNull, slice};

/// Details of an [Error::Pixels] failure.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum PixelError {
    WrongAbi,
    InvalidSize,
    InvalidData,
    Clip,
    Draw,
    Path,
    Viewport,
    Text,
    Atlas,
    Kitty,
    PngEncode,
    PngInvalidOptions,
    PngInvalid,
    PngUnsupported,
    PngTooLarge,
    PngAnimated,
    PngNoMemory,
    /// An unrecognized status from a newer library.
    PngUnknown(u32),
}

impl fmt::Display for PixelError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(match self {
            Self::WrongAbi => "expected Tidal Pixels ABI 1",
            Self::InvalidSize => "expected axes of 1..8192 and at most 8,388,608 pixels",
            Self::InvalidData => "byte count does not match pixel dimensions",
            Self::Clip => "invalid clip or more than 32 active clips",
            Self::Draw => "pixel drawing failed (check geometry, RGB colors and available memory)",
            Self::Path => {
                "path creation or hit test failed (check geometry, complexity and available memory)"
            }
            Self::Viewport => "invalid image viewport dimensions, source size or coordinates",
            Self::Text => "invalid pixel text, font, position or color (maximum 4096 UTF-8 bytes)",
            Self::Atlas => "could not load fallback atlas (check TKA format, 16 MiB limit and available memory)",
            Self::Kitty => {
                "Kitty encoding failed (check nonzero ID, placement and available memory)"
            }
            Self::PngEncode => "PNG encoding failed",
            Self::PngInvalidOptions => "invalid PNG output bounds or background color",
            Self::PngInvalid => "invalid PNG data",
            Self::PngUnsupported => "unsupported PNG format (expected non-interlaced 8-bit PNG)",
            Self::PngTooLarge => "PNG exceeds the byte or dimension limits",
            Self::PngAnimated => "animated PNGs are unsupported",
            Self::PngNoMemory => "PNG decoding allocation failed",
            Self::PngUnknown(code) => return write!(f, "unknown PNG status {code}"),
        })
    }
}

impl std::error::Error for PixelError {}

/// Decode a thumbnail within the specified bounds, preserving aspect ratio.
/// Defaults to 1280 × 960 on white. The decoder never enlarges the source.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PngOptions {
    pub max_width: u32,
    pub max_height: u32,
    /// RGB24 matte for transparent pixels.
    pub background: u32,
    /// Raise the source height limit from 8192 to 32768 for tall screenshots.
    pub allow_tall: bool,
}

impl Default for PngOptions {
    fn default() -> Self {
        Self {
            max_width: 1280,
            max_height: 960,
            background: 0xffffff,
            allow_tall: false,
        }
    }
}

/// Stroke and horizontal alignment for [PixelCanvas::trace].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PixelTraceOptions {
    /// Use 0 for a standalone plot. To align with a [crate::Brush], pass
    /// the width in cells (1..=8192) and allow at least two pixels per cell.
    pub columns: u32,
    /// RGB24 stroke color.
    pub color: u32,
    /// Stroke width in pixels, greater than zero and at most 16.
    pub thickness: f32,
    /// Opacity per segment. Overlapping strokes blend separately.
    pub alpha: u8,
}

impl Default for PixelTraceOptions {
    fn default() -> Self {
        Self {
            columns: 0,
            color: 0x69e1e5,
            thickness: 1.75,
            alpha: 255,
        }
    }
}

/// Projection from a [PixelCanvas::trace] draw. Retains neither the surface
/// nor the samples. Use it to position a marker over a selected sample.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PixelTrace {
    area: Rect,
    columns: u32,
    count: u32,
    min: f32,
    max: f32,
}

impl PixelTrace {
    /// Map a sample to its absolute pixel center before canvas clipping.
    /// Returns None for an invalid index, a gap or a value outside the extent.
    pub fn point(&self, index: usize, value: f32) -> Option<(f32, f32)> {
        let index = u32::try_from(index).ok()?;
        let mut out = [0.; 2];
        // SAFETY: the borrowed C-layout plot and writable float pair are disjoint.
        let ok = unsafe { ffi::tidal_pixels_trace_point(self, index, value, &mut out) };
        (ok == 1).then_some((out[0], out[1]))
    }
}

/// Cell placements and the absolute pixel mapping used for this draw.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PixelHintBarLayout {
    pub cells: HintBarLayout,
    /// Visible portion of the area after applying the current clip.
    pub clip: Rect,
    pub area: Rect,
    pub cell_width: u32,
    pub cell_height: u32,
}

impl PixelHintBarLayout {
    /// Project a local cell rectangle into absolute pixels before clipping.
    pub fn rect(&self, local: Rect) -> Rect {
        Rect::new(
            self.area
                .x
                .saturating_add(local.x.saturating_mul(self.cell_width)),
            self.area
                .y
                .saturating_add(local.y.saturating_mul(self.cell_height)),
            local.w.saturating_mul(self.cell_width),
            local.h.saturating_mul(self.cell_height),
        )
    }

    /// Original shortcut index at an absolute pixel, respecting the draw clip.
    pub fn hit(&self, x: u32, y: u32) -> Option<usize> {
        if x.checked_sub(self.clip.x)? >= self.clip.w || y.checked_sub(self.clip.y)? >= self.clip.h
        {
            return None;
        }
        self.cells.hit(
            x.checked_sub(self.area.x)?.checked_div(self.cell_width)?,
            y.checked_sub(self.area.y)?.checked_div(self.cell_height)?,
        )
    }
}

/// A rectangle in absolute pixel coordinates with an optional corner radius.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub struct PixelRect {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
    pub radius: f32,
}

impl PixelRect {
    pub const fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self {
            x,
            y,
            w,
            h,
            radius: 0.0,
        }
    }

    pub const fn rounded(mut self, radius: f32) -> Self {
        self.radius = radius;
        self
    }
}

/// How the two device-space points define the gradient.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum GradientKind {
    /// Project onto the vector from start to end.
    Linear = 0,
    /// Divide the distance from start by the vector length.
    Radial = 1,
    /// Measure clockwise turns from the vector, with zero at the center.
    Sweep = 2,
}

/// Treatment of positions beyond the gradient.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[repr(u32)]
pub enum GradientSpread {
    /// Clamp to the endpoints.
    Pad = 0,
    /// Wrap every interval.
    Repeat = 1,
    /// Alternate direction on successive intervals.
    Reflect = 2,
}

/// One RGB24 color and opacity at an offset in 0..=1.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct GradientStop {
    pub offset: f32,
    pub color: u32,
    pub alpha: u8,
}

#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq)]
struct NativeStop {
    offset: f32,
    rgb: u32,
    alpha: u32,
}

/// An immutable paint shared by rectangles, path fills and strokes.
/// Stops interpolate in premultiplied OKLab. A clip or path transform
/// leaves the paint fixed in device space. Coordinates, including sample
/// points, must have magnitude at most 1,048,576.
#[repr(C)]
#[derive(Debug, Clone, PartialEq)]
pub struct Gradient {
    kind: GradientKind,
    spread: GradientSpread,
    count: u32,
    start: [f32; 2],
    end: [f32; 2],
    stops: [NativeStop; 16],
}

impl Gradient {
    /// Copy 2..=16 stops in nondecreasing order. At equal offsets the
    /// last stop wins. Start and end must be distinct, finite points.
    pub fn new(
        kind: GradientKind,
        spread: GradientSpread,
        start: (f32, f32),
        end: (f32, f32),
        stops: &[GradientStop],
    ) -> Result<Self> {
        if !(2..=16).contains(&stops.len()) {
            return Err(Error::Pixels(PixelError::Draw));
        }
        check_abi()?;
        let mut paint = Self {
            kind,
            spread,
            count: stops.len() as u32,
            start: start.into(),
            end: end.into(),
            stops: [NativeStop::default(); 16],
        };
        for (dest, stop) in paint.stops.iter_mut().zip(stops) {
            *dest = NativeStop {
                offset: stop.offset,
                rgb: stop.color,
                alpha: stop.alpha.into(),
            };
        }
        // Sampling validates the whole descriptor with the renderer's rules.
        paint.sample(start.0, start.1)?;
        Ok(paint)
    }

    /// Return (RGB24, alpha) before coverage and overall opacity.
    /// Use (x + 0.5, y + 0.5) for the center of pixel (x, y).
    pub fn sample(&self, x: f32, y: f32) -> Result<(u32, u8)> {
        let mut out = [0; 2];
        // SAFETY: the C-layout paint and exclusive output live through the call.
        drawn(unsafe { ffi::tidal_pixels_sample_gradient(self, x, y, &mut out) })?;
        Ok((out[0], out[1] as u8))
    }
}

/// Measurements relative to the top-left of the em box, in pixels.
/// The conservative ink bounds may overhang the advance or start at negative
/// coordinates. All four edges are zero when there is no ink. Clipping,
/// opacity and antialiasing do not affect these measurements.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct TextMetrics {
    /// Horizontal advance returned by [PixelCanvas::text].
    pub advance: f32,
    /// Distance from the top of the em box to the baseline.
    pub baseline: f32,
    pub left: f32,
    pub top: f32,
    pub right: f32,
    pub bottom: f32,
    /// Number of glyphs supplied by the surface's atlas.
    pub fallback: u32,
    /// Number of substitutions for unavailable glyphs.
    pub missing: u32,
}

/// Proportional pixel font. Use [PixelSurface::set_atlas] for fallback
/// glyphs or [PixelCanvas::mask] for externally shaped text.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PixelFont {
    /// Height in pixels, 1..=256.
    pub size: f32,
    pub bold: bool,
    /// Extra letter spacing in pixels, -64..=64.
    pub tracking: f32,
}

impl PixelFont {
    pub const fn new(size: f32) -> Self {
        Self {
            size,
            bold: false,
            tracking: 0.0,
        }
    }

    /// Built-in horizontal advance for up to 4096 bytes of UTF-8.
    /// Use [PixelSurface::metrics] to include a fallback atlas.
    pub fn measure(self, text: &str) -> Result<f32> {
        check_abi()?;
        let len = text_len(text)?;
        // SAFETY: text is valid UTF-8 for len bytes, borrowed only for the call.
        advance(unsafe {
            ffi::tidal_pixels_measure(
                text.as_ptr(),
                len,
                self.size,
                self.bold.into(),
                self.tracking,
            )
        })
    }
}

pub(crate) fn check_abi() -> Result<()> {
    // SAFETY: a parameterless query.
    if unsafe { ffi::tidal_pixels_version() } == 1 {
        Ok(())
    } else {
        Err(Error::Pixels(PixelError::WrongAbi))
    }
}

fn check_size(w: u32, h: u32) -> Result<()> {
    if w == 0 || h == 0 || w > 8192 || h > 8192 || w * h > 1 << 23 {
        return Err(Error::Pixels(PixelError::InvalidSize));
    }
    Ok(())
}

fn data_len(bytes: &[u8], (w, h): (u32, u32), channels: u32) -> Result<u32> {
    check_size(w, h)?;
    let len = w * h * channels;
    if bytes.len() != len as usize {
        return Err(Error::Pixels(PixelError::InvalidData));
    }
    Ok(len)
}

fn text_len(text: &str) -> Result<u32> {
    if text.len() > 4096 {
        return Err(Error::Pixels(PixelError::Text));
    }
    Ok(text.len() as u32)
}

fn advance(value: f32) -> Result<f32> {
    if value >= 0.0 {
        Ok(value)
    } else {
        Err(Error::Pixels(PixelError::Text))
    }
}

/// An owned RGB24 image. Requires the `pixels` feature and matching native
/// library. All operations are in memory. Borrow a [PixelCanvas] to paint.
/// A surface has one owner and cannot be sent or shared between threads.
///
/// ```
/// use tidal_kit::{PixelSurface, PixelRect, ImageOptions, Tidal};
/// let mut image = PixelSurface::new(120, 60)?;
/// let mut canvas = image.canvas();
/// canvas.clear(0x101828)?;
/// canvas.with_clip(PixelRect::new(0., 0., 60., 60.), |c| {
///     c.circle(60., 30., 25., 0x20c997, 255)
/// })?;
/// let mut ui = Tidal::new(60, 15)?;
/// let area = ui.area();
/// image.draw_to(&mut ui, area, ImageOptions::default())?;
/// # Ok::<(), tidal_kit::Error>(())
/// ```
///
/// ```compile_fail
/// let mut image = tidal_kit::PixelSurface::new(1, 1).unwrap();
/// let rgb = image.rgb();
/// image.resize(2, 2).unwrap();
/// println!("{rgb:?}");
/// ```
pub struct PixelSurface {
    // NonNull keeps the exclusive handle local to its owning thread.
    ctx: NonNull<c_void>,
}

impl Drop for PixelSurface {
    fn drop(&mut self) {
        // SAFETY: no canvas, RGB or encoding borrow can outlive this sole owner.
        unsafe { ffi::tidal_pixels_destroy(self.ctx.as_ptr()) }
    }
}

impl PixelSurface {
    /// Create a black image. Each axis is 1..=8192, at most 8,388,608 pixels.
    pub fn new(width: u32, height: u32) -> Result<Self> {
        check_abi()?;
        check_size(width, height)?;
        // SAFETY: checked dimensions. Null reports allocation failure.
        let ctx = NonNull::new(unsafe { ffi::tidal_pixels_create(width, height) })
            .ok_or(Error::Allocation)?;
        Ok(Self { ctx })
    }

    /// Decode a PNG from memory. See [Self::load_png] for limits.
    pub fn from_png(bytes: &[u8], options: PngOptions) -> Result<Self> {
        let mut image = Self::new(1, 1)?;
        image.load_png(bytes, options)?;
        Ok(image)
    }

    /// Replace the image on success, keeping the old pixels on any error.
    /// Accepts non-interlaced 8-bit static PNGs up to 16 MiB and 16,777,216
    /// source pixels. The maximum source width is 8192. The maximum source
    /// height is 8192 or 32768 with [PngOptions::allow_tall]. Output bounds
    /// follow [Self::new]. Decode errors are reported as [Error::Pixels].
    ///
    /// ```
    /// use tidal_kit::{Error, PixelError, PixelSurface, PngOptions};
    /// let mut image = PixelSurface::new(2, 1)?;
    /// let result = image.load_png(b"bad data", PngOptions::default());
    /// assert_eq!(result, Err(Error::Pixels(PixelError::PngInvalid)));
    /// assert_eq!(image.rgb(), &[0; 6]);
    /// # Ok::<(), Error>(())
    /// ```
    pub fn load_png(&mut self, bytes: &[u8], options: PngOptions) -> Result<()> {
        self.decode_png(
            bytes,
            options.max_width,
            options.max_height,
            options.background,
            options.allow_tall.into(),
        )
    }

    /// Decode at original dimensions over an RGB background. A PNG larger
    /// than 8,192 on either axis or 8,388,608 pixels returns
    /// [PixelError::PngTooLarge]. Failure leaves the image unchanged.
    pub fn load_png_exact(&mut self, bytes: &[u8], background: u32) -> Result<()> {
        self.decode_png(bytes, 0, 0, background, 2) // TIDAL_PNG_EXACT
    }

    fn decode_png(
        &mut self,
        bytes: &[u8],
        width: u32,
        height: u32,
        background: u32,
        flags: u32,
    ) -> Result<()> {
        if bytes.len() > 16 << 20 {
            return Err(Error::Pixels(PixelError::PngTooLarge));
        }
        // SAFETY: exclusive live handle, disjoint input borrowed for a checked
        // byte count. Rust borrows prevent stale views after replacement.
        let status = unsafe {
            ffi::tidal_pixels_load_png_status(
                self.ctx.as_ptr(),
                bytes.as_ptr(),
                bytes.len() as u32,
                width,
                height,
                background,
                flags,
            )
        };
        Err(Error::Pixels(match status {
            0 => return Ok(()),
            1 => PixelError::PngInvalidOptions,
            2 => PixelError::PngInvalid,
            3 => PixelError::PngUnsupported,
            4 => PixelError::PngTooLarge,
            5 => PixelError::PngAnimated,
            6 => PixelError::PngNoMemory,
            other => PixelError::PngUnknown(other),
        }))
    }

    /// A changed size clears the surface to black. Failure preserves it.
    pub fn resize(&mut self, width: u32, height: u32) -> Result<()> {
        check_size(width, height)?;
        // SAFETY: exclusive access precludes active clips and borrowed buffers.
        if unsafe { ffi::tidal_pixels_resize(self.ctx.as_ptr(), width, height) } == 1 {
            Ok(())
        } else {
            Err(Error::Allocation)
        }
    }

    /// Copy a nonempty `.tka` fallback atlas (up to 16 MiB) onto this surface.
    /// Missing glyphs use masks at the exact pixel size for both weights.
    /// The atlas survives resizing. Failure preserves the previous atlas.
    /// Existing pixels stay unchanged until you redraw.
    pub fn set_atlas(&mut self, bytes: &[u8]) -> Result<()> {
        if bytes.is_empty() || bytes.len() > 16 << 20 {
            return Err(Error::Pixels(PixelError::Atlas));
        }
        // SAFETY: the checked byte slice lives through the synchronous copy.
        let ok = unsafe {
            ffi::tidal_pixels_set_atlas(self.ctx.as_ptr(), bytes.as_ptr(), bytes.len() as u32)
        };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::Pixels(PixelError::Atlas))
        }
    }

    /// Release this surface's fallback masks without repainting.
    pub fn clear_atlas(&mut self) -> Result<()> {
        // SAFETY: a null pointer and zero length explicitly clear the atlas.
        if unsafe { ffi::tidal_pixels_set_atlas(self.ctx.as_ptr(), std::ptr::null(), 0) } == 1 {
            Ok(())
        } else {
            Err(Error::Pixels(PixelError::Atlas))
        }
    }

    /// Measure up to 4096 UTF-8 bytes with the same fallback masks, kerning
    /// and tracking as [PixelCanvas::text]. This does not draw.
    pub fn metrics(&self, text: &str, font: PixelFont) -> Result<TextMetrics> {
        let len = text_len(text)?;
        let mut out = TextMetrics::default();
        // SAFETY: the surface and bounded UTF-8 slice stay live during this
        // read-only query. The exclusive C-layout output is disjoint.
        let ok = unsafe {
            ffi::tidal_pixels_metrics(
                self.ctx.as_ptr(),
                text.as_ptr(),
                len,
                font.size,
                font.bold.into(),
                font.tracking,
                &mut out,
            )
        };
        if ok == 1 {
            Ok(out)
        } else {
            Err(Error::Pixels(PixelError::Text))
        }
    }

    /// Current width in pixels.
    pub fn width(&self) -> u32 {
        // SAFETY: read-only query of the live handle.
        unsafe { ffi::tidal_pixels_width(self.ctx.as_ptr()) }
    }

    /// Current height in pixels.
    pub fn height(&self) -> u32 {
        // SAFETY: read-only query of the live handle.
        unsafe { ffi::tidal_pixels_height(self.ctx.as_ptr()) }
    }

    /// Fit this image into a target measured in pixels. The viewport stores
    /// the source size and can be reused with any image of that size.
    pub fn viewport(&self, width: u32, height: u32) -> Result<ImageViewport> {
        ImageViewport::new((self.width(), self.height()), (width, height))
    }

    fn byte_len(&self) -> usize {
        // The native surface limits this to 3 * 8,388,608 bytes.
        (self.width() * self.height() * 3) as usize
    }

    /// Borrow tightly packed bytes in row order, three per pixel (R, G, B).
    pub fn rgb(&self) -> &[u8] {
        // SAFETY: a live surface always owns byte_len initialized bytes,
        // and the shared borrow excludes mutation until this view expires.
        unsafe { slice::from_raw_parts(ffi::tidal_pixels_data(self.ctx.as_ptr()), self.byte_len()) }
    }

    /// Read one absolute 0xRRGGBB pixel, or None outside the surface.
    pub fn color_at(&self, x: u32, y: u32) -> Option<u32> {
        // SAFETY: the shared borrow keeps the handle alive and the native
        // operation checks both coordinates before reading.
        let color = unsafe { ffi::tidal_pixels_color_at(self.ctx.as_ptr(), x, y) };
        (color != u32::MAX).then_some(color)
    }

    /// Borrow all RGB bytes exclusively for in-place edits.
    pub fn rgb_mut(&mut self) -> &mut [u8] {
        // SAFETY: same layout as rgb(), with the only live mutable borrow.
        unsafe {
            slice::from_raw_parts_mut(ffi::tidal_pixels_data(self.ctx.as_ptr()), self.byte_len())
        }
    }

    /// Borrow the image for drawing. Drop the canvas to access its RGB bytes.
    pub fn canvas(&mut self) -> PixelCanvas<'_> {
        PixelCanvas { image: self }
    }

    /// Paint shortcuts in an absolute pixel area. Start with 10 by 24 pixels
    /// per cell. Area endpoints and positive cell dimensions must be <= 8192.
    /// `Ok(None)` requests [Tidal::hint_bar] for unavailable glyphs or type
    /// too small to draw. Both fallback and errors leave the image untouched.
    ///
    /// ```
    /// use tidal_kit::{Hint, HintBarOptions, ImageOptions, PixelSurface, Rect, Tidal};
    /// let mut image = PixelSurface::new(240, 24)?;
    /// let mut ui = Tidal::new(24, 1)?;
    /// let items = [Hint::new("S", "保存")];
    /// let options = HintBarOptions::default();
    /// let area = Rect::new(0, 0, 240, 24);
    /// let cells = match image.hint_bar(area, 10, 24, &items, options)? {
    ///     Some(layout) => {
    ///         let dest = ui.area();
    ///         image.draw_to(&mut ui, dest, ImageOptions::default())?;
    ///         layout.cells
    ///     }
    ///     None => ui.hint_bar(ui.area(), &items, options)?,
    /// };
    /// assert_eq!(cells.shown, 1);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn hint_bar(
        &mut self,
        area: Rect,
        cell_width: u32,
        cell_height: u32,
        items: &[Hint<'_>],
        options: HintBarOptions<'_>,
    ) -> Result<Option<PixelHintBarLayout>> {
        let mut clip = Rect::default();
        let cells = hints::with_hint_bar(items, options, |raw, opts, slots, out| {
            // SAFETY: exclusive live surface. Both slices have count entries,
            // outputs are disjoint, and native code retains no borrowed text.
            unsafe {
                ffi::tidal_pixels_hint_bar(
                    self.ctx.as_ptr(),
                    &area,
                    cell_width,
                    cell_height,
                    raw.as_ptr(),
                    raw.len() as u32,
                    opts,
                    &options.theme,
                    slots.as_mut_ptr(),
                    out,
                    &mut clip,
                )
            }
        })?;
        Ok(cells.map(|cells| PixelHintBarLayout {
            cells,
            clip,
            area,
            cell_width,
            cell_height,
        }))
    }

    /// Draw into a terminal cell rectangle. Uses the same presentation and
    /// fallback rules as [Tidal::draw_rgb], including opt-in native panes.
    pub fn draw_to(&self, ui: &mut Tidal, area: Rect, options: ImageOptions) -> Result<()> {
        ui.draw_rgb(area, self.rgb(), self.width(), self.height(), options)
    }

    /// Borrow the RGB data for [crate::Canvas::draw_rgb]. The destination
    /// is clipped in local coordinates before fitting the image.
    pub fn draw_to_canvas(
        &self,
        canvas: &mut crate::Canvas<'_>,
        area: Rect,
        options: ImageOptions,
    ) -> Result<()> {
        canvas.draw_rgb(area, self.rgb(), self.width(), self.height(), options)
    }

    /// Encode the whole surface as a lossless, non-interlaced RGB8 PNG.
    /// The bytes borrow the surface's output buffer. Use `.to_vec()` to
    /// keep them while drawing or encoding another image. Large exports
    /// can exceed the 16 MiB input limit of [Self::load_png_exact].
    ///
    /// ```compile_fail
    /// let mut image = tidal_kit::PixelSurface::new(1, 1).unwrap();
    /// let png = image.encode_png().unwrap();
    /// image.kitty(1, 1, 1).unwrap();
    /// println!("{png:?}");
    /// ```
    pub fn encode_png(&mut self) -> Result<&[u8]> {
        // SAFETY: exclusive live handle. The output borrow prevents reuse.
        let len = unsafe { ffi::tidal_pixels_encode_png(self.ctx.as_ptr()) };
        self.output(len, PixelError::PngEncode)
    }

    /// Encode at the cursor, with placement in cells and a unique nonzero ID.
    /// Send only to a known Kitty Graphics terminal. Use `.to_vec()` to keep
    /// the bytes while painting another frame.
    ///
    /// ```compile_fail
    /// let mut image = tidal_kit::PixelSurface::new(1, 1).unwrap();
    /// let frame = image.kitty(1, 1, 1).unwrap();
    /// image.remove_kitty(1).unwrap();
    /// println!("{frame:?}");
    /// ```
    pub fn kitty(&mut self, id: u32, cols: u32, rows: u32) -> Result<&[u8]> {
        // SAFETY: exclusive live handle. The encoder validates the placement.
        let len = unsafe { ffi::tidal_pixels_kitty(self.ctx.as_ptr(), id, cols, rows) };
        self.output(len, PixelError::Kitty)
    }

    /// Encode deletion of the Kitty image with this nonzero ID.
    pub fn remove_kitty(&mut self, id: u32) -> Result<&[u8]> {
        // SAFETY: exclusive live handle. The encoder validates the ID.
        let len = unsafe { ffi::tidal_pixels_remove_kitty(self.ctx.as_ptr(), id) };
        self.output(len, PixelError::Kitty)
    }

    fn output(&mut self, len: u32, failure: PixelError) -> Result<&[u8]> {
        if len == 0 {
            return Err(Error::Pixels(failure));
        }
        // SAFETY: called immediately after a successful encoding of len
        // bytes. The exclusive borrow prevents the next encode or resize.
        unsafe {
            Ok(slice::from_raw_parts(
                ffi::tidal_pixels_output(self.ctx.as_ptr()),
                len as usize,
            ))
        }
    }
}

/// Exclusive drawing access from [PixelSurface::canvas]. Coordinates are
/// absolute, even within clips. Colors are `0xRRGGBB`, alpha runs from
/// transparent (0) to opaque (255). Floating-point drawing coordinates must be
/// finite with magnitude at most 1,048,576. Dimensions, thicknesses and radii
/// must be nonnegative.
/// Drawing offscreen is valid.
pub struct PixelCanvas<'a> {
    image: &'a mut PixelSurface,
}

pub(crate) fn drawn(status: u32) -> Result<()> {
    if status == 1 {
        Ok(())
    } else {
        Err(Error::Pixels(PixelError::Draw))
    }
}

impl PixelCanvas<'_> {
    pub(crate) fn ctx(&mut self) -> *mut c_void {
        self.image.ctx.as_ptr()
    }

    /// Intersect the active clip with the rectangle's square bounds (radius
    /// ignored). Nest up to 32 levels. Restores the previous clip on return,
    /// error or panic unwinding. Already drawn pixels remain.
    pub fn with_clip<T>(
        &mut self,
        r: PixelRect,
        paint: impl FnOnce(&mut PixelCanvas<'_>) -> Result<T>,
    ) -> Result<T> {
        struct Clip<'a>(&'a mut PixelSurface);
        impl Drop for Clip<'_> {
            fn drop(&mut self) {
                // SAFETY: paired with one successful push. The owner stays
                // borrowed here, even if the temporary canvas is moved.
                unsafe {
                    ffi::tidal_pixels_pop_clip(self.0.ctx.as_ptr());
                }
            }
        }
        // SAFETY: exclusive live handle. Only a successful push needs a pop.
        if unsafe { ffi::tidal_pixels_push_clip(self.ctx(), r.x, r.y, r.w, r.h) } != 1 {
            return Err(Error::Pixels(PixelError::Clip));
        }
        let guard = Clip(self.image);
        paint(&mut guard.0.canvas())
    }

    /// Like [PixelSurface::hint_bar]. The current clip limits drawing and
    /// pointer hits while layout uses the full area.
    pub fn hint_bar(
        &mut self,
        area: Rect,
        cell_width: u32,
        cell_height: u32,
        items: &[Hint<'_>],
        options: HintBarOptions<'_>,
    ) -> Result<Option<PixelHintBarLayout>> {
        self.image
            .hint_bar(area, cell_width, cell_height, items, options)
    }

    /// Fill the current clip.
    pub fn clear(&mut self, rgb: u32) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe { ffi::tidal_pixels_clear(self.ctx(), rgb) })
    }

    /// Blend a single pixel.
    pub fn pixel(&mut self, x: i32, y: i32, rgb: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe { ffi::tidal_pixels_pixel(self.ctx(), x, y, rgb, alpha.into()) })
    }

    /// Fill a rectangle, optionally rounded.
    pub fn rect(&mut self, r: PixelRect, rgb: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe {
            ffi::tidal_pixels_rect(self.ctx(), r.x, r.y, r.w, r.h, r.radius, rgb, alpha.into())
        })
    }

    /// Draw a rectangular outline.
    pub fn border(&mut self, r: PixelRect, thickness: f32, rgb: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe {
            ffi::tidal_pixels_border(
                self.ctx(),
                r.x,
                r.y,
                r.w,
                r.h,
                r.radius,
                thickness,
                rgb,
                alpha.into(),
            )
        })
    }

    /// Fill a rectangle with a vertical color gradient.
    pub fn gradient(&mut self, r: PixelRect, top: u32, bottom: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe {
            ffi::tidal_pixels_gradient(
                self.ctx(),
                r.x,
                r.y,
                r.w,
                r.h,
                r.radius,
                top,
                bottom,
                alpha.into(),
            )
        })
    }

    /// Fill an optionally rounded rectangle. Overall alpha multiplies stop opacity.
    pub fn paint_rect(&mut self, r: PixelRect, paint: &Gradient, alpha: u8) -> Result<()> {
        // SAFETY: exclusive canvas and an immutable paint borrowed for this call.
        drawn(unsafe {
            ffi::tidal_pixels_paint_rect(
                self.ctx(),
                r.x,
                r.y,
                r.w,
                r.h,
                r.radius,
                paint,
                alpha.into(),
            )
        })
    }

    /// Draw a shadow with blur from 0 to 256 pixels.
    pub fn shadow(&mut self, r: PixelRect, blur: f32, rgb: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe {
            ffi::tidal_pixels_shadow(
                self.ctx(),
                r.x,
                r.y,
                r.w,
                r.h,
                r.radius,
                blur,
                rgb,
                alpha.into(),
            )
        })
    }

    /// Blur and tint a region. Blur is 0..=256. May allocate up to one extra
    /// surface of scratch space, retained for reuse.
    pub fn glass(&mut self, r: PixelRect, blur: u32, tint: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe {
            ffi::tidal_pixels_glass(
                self.ctx(),
                r.x,
                r.y,
                r.w,
                r.h,
                r.radius,
                blur,
                tint,
                alpha.into(),
            )
        })
    }

    /// Draw a filled circle centered at (x, y).
    pub fn circle(&mut self, x: f32, y: f32, radius: f32, rgb: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe { ffi::tidal_pixels_circle(self.ctx(), x, y, radius, rgb, alpha.into()) })
    }

    /// Draw a soft radial glow centered at (x, y).
    pub fn glow(&mut self, x: f32, y: f32, radius: f32, rgb: u32, alpha: u8) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe { ffi::tidal_pixels_glow(self.ctx(), x, y, radius, rgb, alpha.into()) })
    }

    /// Draw a line between two pixel coordinates.
    pub fn line(
        &mut self,
        from: (f32, f32),
        to: (f32, f32),
        thickness: f32,
        rgb: u32,
        alpha: u8,
    ) -> Result<()> {
        // SAFETY: exclusive live handle and scalar arguments.
        drawn(unsafe {
            ffi::tidal_pixels_line(
                self.ctx(),
                from.0,
                from.1,
                to.0,
                to.1,
                thickness,
                rgb,
                alpha.into(),
            )
        })
    }

    /// Stroke up to 1,048,576 regularly spaced samples over the existing
    /// pixels. The nonempty area uses absolute integer pixels and must fit
    /// within 8192 × 8192. Drawing intersects the current clip. NaN and
    /// infinite samples break the line. Supply finite (min, max) bounds
    /// with min <= max. Equal bounds center the line.
    ///
    /// Samples are borrowed only during this call. Invalid input returns
    /// [PixelError::Draw] without changing pixels.
    ///
    /// ```
    /// use tidal_kit::{Brush, PixelSurface, PixelTraceOptions, Rect, Tidal};
    /// let samples = [1., 3., 2., f32::NAN, 4.];
    /// let mut ui = Tidal::new(8, 2)?;
    /// let mut brush = Brush::default();
    /// let plot = brush.draw(&mut ui, Rect::new(0, 0, 8, 2), &samples, Default::default())?;
    /// brush.set(Some(1..2))?;
    /// let mut image = PixelSurface::new(64, 32)?;
    /// let options = PixelTraceOptions { columns: plot.area.w, ..Default::default() };
    /// let trace = image.canvas().trace(Rect::new(0, 0, 64, 32), &samples, plot.extent().unwrap(), options)?;
    /// if let Some(i) = brush.cursor() {
    ///     if let Some((x, y)) = trace.point(i, samples[i]) {
    ///         image.canvas().circle(x, y, 2., 0xffcc66, 255)?;
    ///     }
    /// }
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn trace(
        &mut self,
        area: Rect,
        values: &[f32],
        extent: (f32, f32),
        options: PixelTraceOptions,
    ) -> Result<PixelTrace> {
        if values.len() > crate::TracePlot::MAX_SAMPLES {
            return Err(Error::Pixels(PixelError::Draw));
        }
        let plot = PixelTrace {
            area,
            columns: options.columns,
            count: values.len() as u32,
            min: extent.0,
            max: extent.1,
        };
        // SAFETY: the exclusive canvas, C-layout projection and aligned
        // slice of exactly count samples live through the synchronous call.
        drawn(unsafe {
            ffi::tidal_pixels_trace(
                self.ctx(),
                &plot,
                values.as_ptr(),
                options.thickness,
                options.color,
                options.alpha.into(),
            )
        })?;
        Ok(plot)
    }

    /// Paint a fitted or zoomed image at an absolute pixel origin. Drawing
    /// respects the current clip and leaves margins untouched. Each origin
    /// coordinate must be within ±1,048,576. An invalid origin or mismatched
    /// source size returns [PixelError::Viewport] without drawing.
    ///
    /// The source must be distinct from the destination.
    ///
    /// ```compile_fail
    /// use tidal_kit::{PixelSurface, Sampling};
    /// let mut image = PixelSurface::new(4, 2).unwrap();
    /// let view = image.viewport(4, 2).unwrap();
    /// image.canvas().draw_view(&image, &view, (0, 0), Sampling::Auto, 255).unwrap();
    /// ```
    pub fn draw_view(
        &mut self,
        source: &PixelSurface,
        view: &ImageViewport,
        origin: (i32, i32),
        sampling: Sampling,
        alpha: u8,
    ) -> Result<()> {
        // SAFETY: exclusive destination and disjoint, borrowed source and
        // viewport. Neither pointer is retained after this call.
        viewport::checked(unsafe {
            ffi::tidal_pixels_draw_view(
                self.ctx(),
                source.ctx.as_ptr(),
                view,
                origin.0,
                origin.1,
                sampling as u32,
                alpha.into(),
            )
        })
    }

    /// Scale packed RGB24 from a (width, height) source into the destination.
    /// Source dimensions follow [PixelSurface::new].
    pub fn composite(
        &mut self,
        rgb: &[u8],
        size: (u32, u32),
        dest: PixelRect,
        alpha: u8,
    ) -> Result<()> {
        let len = data_len(rgb, size, 3)?;
        // SAFETY: the exact-length slice cannot overlap the exclusively
        // borrowed canvas and is read only during this call.
        drawn(unsafe {
            ffi::tidal_pixels_composite(
                self.ctx(),
                rgb.as_ptr(),
                len,
                size.0,
                size.1,
                dest.x,
                dest.y,
                dest.w,
                dest.h,
                dest.radius,
                alpha.into(),
            )
        })
    }

    /// Paint an icon or shaped text using one coverage byte per source pixel.
    /// Pass (width, height) and the destination (x, y) in pixels.
    pub fn mask(
        &mut self,
        coverage: &[u8],
        size: (u32, u32),
        at: (i32, i32),
        rgb: u32,
        alpha: u8,
    ) -> Result<()> {
        let len = data_len(coverage, size, 1)?;
        // SAFETY: the exact-length coverage slice is disjoint and live for the call.
        drawn(unsafe {
            ffi::tidal_pixels_mask(
                self.ctx(),
                coverage.as_ptr(),
                len,
                size.0,
                size.1,
                at.0,
                at.1,
                rgb,
                alpha.into(),
            )
        })
    }

    /// [PixelSurface::metrics] while painting, independent of the active clip.
    pub fn metrics(&self, text: &str, font: PixelFont) -> Result<TextMetrics> {
        self.image.metrics(text, font)
    }

    /// Draw up to 4096 UTF-8 bytes with the top left of the em box at
    /// (x, y) and return the same advance in pixels as [Self::metrics].
    pub fn text(
        &mut self,
        x: f32,
        y: f32,
        text: &str,
        font: PixelFont,
        rgb: u32,
        alpha: u8,
    ) -> Result<f32> {
        let len = text_len(text)?;
        // SAFETY: the UTF-8 slice is valid for len bytes and is not retained.
        advance(unsafe {
            ffi::tidal_pixels_text(
                self.ctx(),
                x,
                y,
                text.as_ptr(),
                len,
                font.size,
                font.bold.into(),
                font.tracking,
                rgb,
                alpha.into(),
            )
        })
    }
}
