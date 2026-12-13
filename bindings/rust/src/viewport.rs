//! Shared image geometry for drawing and pointer input.
use crate::{pixel_ffi as ffi, pixels, Error, PixelError, Result};
use std::mem::MaybeUninit;

/// How [draw_view](crate::PixelCanvas::draw_view) samples the source.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum Sampling {
    /// Average the covered area when shrinking. Keep sharp pixels when enlarging.
    #[default]
    Auto = 0,
    /// Pick the nearest source pixel at every scale.
    Nearest = 1,
    /// Blend neighboring pixels with bilinear interpolation at every scale.
    Linear = 2,
}

pub(crate) fn checked(status: u32) -> Result<()> {
    if status == 1 {
        Ok(())
    } else {
        Err(Error::Pixels(PixelError::Viewport))
    }
}

/// A fitted image with independent pan and zoom. The viewport holds only
/// geometry. Copy it freely and keep it when replacing a same-size image.
///
/// Target positions are local to the viewport, even when it is drawn at an
/// offset. Pixel (x, y) has center (x + 0.5, y + 0.5). Geometry inputs must
/// be finite with magnitude at most 1,048,576. Errors leave the view unchanged.
///
/// ```
/// use tidal_kit::{PixelSurface, Sampling};
/// let mut source = PixelSurface::new(8, 4)?;
/// source.canvas().pixel(4, 2, 0x55cddd, 255)?;
/// let mut view = source.viewport(16, 16)?;
/// assert_eq!(view.pixel_at(8.5, 1.5)?, None); // top margin
/// view.zoom_at(2., 8.5, 8.5)?;
/// assert_eq!(view.pixel_at(8.5, 8.5)?, Some((4, 2)));
/// let mut target = PixelSurface::new(16, 16)?;
/// target.canvas().draw_view(&source, &view, (0, 0), Sampling::Auto, 255)?;
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ImageViewport {
    // Only native operations construct and update this record.
    source_width: u32,
    source_height: u32,
    width: u32,
    height: u32,
    center_x: f64,
    center_y: f64,
    zoom: f64,
}

impl ImageViewport {
    /// Fit a source into a target, preserving aspect ratio. Both sizes are
    /// (width, height) in pixels. Source axes are 1..=8192 and target axes
    /// 1..=65535. For an existing image, see [crate::PixelSurface::viewport].
    pub fn new(source: (u32, u32), target: (u32, u32)) -> Result<Self> {
        pixels::check_abi()?;
        let mut view = MaybeUninit::uninit();
        // SAFETY: the exclusive output is aligned and sized for the C record.
        checked(unsafe {
            ffi::tidal_pixels_view_init(view.as_mut_ptr(), source.0, source.1, target.0, target.1)
        })?;
        // SAFETY: success initializes all fields.
        Ok(unsafe { view.assume_init() })
    }

    /// Source (width, height) required at draw time.
    pub const fn source_size(&self) -> (u32, u32) {
        (self.source_width, self.source_height)
    }

    /// Target (width, height), including any margins.
    pub const fn target_size(&self) -> (u32, u32) {
        (self.width, self.height)
    }

    /// Source point at the middle of the target.
    pub const fn center(&self) -> (f64, f64) {
        (self.center_x, self.center_y)
    }

    /// Magnification relative to the fitted size. Starts at 1.
    pub const fn zoom(&self) -> f64 {
        self.zoom
    }

    /// Target pixels per source pixel, including fit and zoom.
    pub fn scale(&self) -> f64 {
        // SAFETY: private fields ensure the view is initialized and valid.
        unsafe { ffi::tidal_pixels_view_scale(self) }
    }

    /// Change the target size, preserving zoom and keeping the center
    /// within the new bounds.
    pub fn resize(&mut self, width: u32, height: u32) -> Result<()> {
        // SAFETY: exclusive view and scalar dimensions.
        checked(unsafe { ffi::tidal_pixels_view_resize(self, width, height) })
    }

    /// Center the whole image at the fitted scale in the current target.
    pub fn reset(&mut self) -> Result<()> {
        // SAFETY: exclusive view.
        checked(unsafe { ffi::tidal_pixels_view_reset(self) })
    }

    /// Center on a source point as far as the image bounds permit.
    pub fn move_to(&mut self, x: f64, y: f64) -> Result<()> {
        // SAFETY: exclusive view and scalar coordinates.
        checked(unsafe { ffi::tidal_pixels_view_move_to(self, x, y) })
    }

    /// Move the picture by a pointer displacement in target pixels.
    pub fn drag(&mut self, dx: f64, dy: f64) -> Result<()> {
        // SAFETY: exclusive view and scalar displacement.
        checked(unsafe { ffi::tidal_pixels_view_drag(self, dx, dy) })
    }

    /// Set absolute zoom relative to fit, clamped to 1..=8192. Hold the
    /// source point under the target-local anchor where the bounds permit.
    pub fn zoom_at(&mut self, zoom: f64, x: f64, y: f64) -> Result<()> {
        // SAFETY: exclusive view and scalar zoom and coordinates.
        checked(unsafe { ffi::tidal_pixels_view_zoom_at(self, zoom, x, y) })
    }

    /// Map a source point to target-local coordinates without clipping.
    pub fn project(&self, x: f64, y: f64) -> Result<(f64, f64)> {
        let mut out = [0.; 2];
        // SAFETY: read-only view and a separate output of two doubles.
        checked(unsafe { ffi::tidal_pixels_view_project(self, x, y, &mut out) })?;
        Ok((out[0], out[1]))
    }

    /// Map a target-local point to continuous source coordinates without clipping.
    pub fn unproject(&self, x: f64, y: f64) -> Result<(f64, f64)> {
        let mut out = [0.; 2];
        // SAFETY: read-only view and a separate output of two doubles.
        checked(unsafe { ffi::tidal_pixels_view_unproject(self, x, y, &mut out) })?;
        Ok((out[0], out[1]))
    }

    /// Return the zero-based source pixel, or None outside the target or in
    /// its margins. This geometric query ignores the destination canvas clip.
    pub fn pixel_at(&self, x: f64, y: f64) -> Result<Option<(u32, u32)>> {
        let mut out = [0; 2];
        // SAFETY: read-only view and two writable indices, read only on a hit.
        match unsafe { ffi::tidal_pixels_view_pixel_at(self, x, y, &mut out) } {
            0 => Ok(None),
            1 => Ok(Some((out[0], out[1]))),
            _ => Err(Error::Pixels(PixelError::Viewport)),
        }
    }
}
