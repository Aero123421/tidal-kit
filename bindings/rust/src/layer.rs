//! Retain cell content independently of its original surface.
use crate::{ffi, widgets::drawn, Error, Rect, Result, Tidal};
use std::{ffi::c_void, ptr::NonNull};

/// How to copy a [Layer]. By default start at its top left and copy spaces.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct LayerOptions {
    /// Columns to skip from the layer's left edge.
    pub source_x: u32,
    /// Rows to skip from the layer's top edge.
    pub source_y: u32,
    /// Leave the destination under plain spaces intact, even if colored.
    /// Spaces carrying combining marks are still copied.
    pub skip_spaces: bool,
}

/// An immutable copy of a clipped rectangle of cells, including styles.
/// A layer can outlive its original screen. Draw it on any [Tidal] screen
/// in the same library instance. Drop releases its native storage.
///
/// Cache a static pane before drawing changing labels or overlays. Rebuild
/// it when content, dimensions, theme or the chosen representation changes.
///
/// ```
/// use tidal_kit::{ImageOptions, Rect, Tidal};
/// let mut ui = Tidal::new(12, 4)?;
/// let pane = Rect::new(0, 0, 12, 3);
/// ui.draw_rgb(pane, &[255, 0, 0, 0, 0, 255], 2, 1, ImageOptions::default())?;
/// let saved = ui.capture_layer(pane)?;
/// let original = ui.snapshot()?;
/// ui.render()?;
/// // A later draw can restore the exact image cells without resampling.
/// ui.clear(0);
/// ui.draw_layer(pane, &saved, Default::default())?;
/// assert_eq!(ui.snapshot()?, original);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug)]
pub struct Layer {
    handle: NonNull<c_void>,
    bounds: Rect,
}

impl Layer {
    /// Clipped source rectangle in absolute screen cells, even when captured
    /// from a nested [crate::Canvas]. Drawing uses layer-local source offsets.
    pub const fn bounds(&self) -> Rect {
        self.bounds
    }

    pub const fn width(&self) -> u32 {
        self.bounds.w
    }

    pub const fn height(&self) -> u32 {
        self.bounds.h
    }

    pub const fn is_empty(&self) -> bool {
        self.bounds.is_empty()
    }
}

impl Drop for Layer {
    fn drop(&mut self) {
        // SAFETY: this is the unique owner and all drawing borrows have ended.
        unsafe { ffi::tidal_layer_destroy(self.handle.as_ptr()) }
    }
}

impl Tidal {
    /// Copy the cells in the clipped area without rendering or moving the cursor.
    /// Empty captures are valid. Returns [Error::LayerCapture] for a pending
    /// high-resolution image in the area or an allocation failure.
    pub fn capture_layer(&self, area: Rect) -> Result<Layer> {
        let mut bounds = Rect::default();
        // SAFETY: capture only reads the live screen, copies the source cells
        // and writes one separate rectangle on success. No pointers are retained.
        let handle = NonNull::new(unsafe {
            ffi::tidal_layer_capture(self.ctx.as_ptr(), &area, &mut bounds)
        })
        .ok_or(Error::LayerCapture)?;
        Ok(Layer { handle, bounds })
    }

    /// Copy complete glyphs at the top left of the clipped destination
    /// without scaling. Glyphs cut by capture, crop or clipping are skipped.
    /// Source offsets outside the layer draw nothing. The destination keeps
    /// its text cursor. As with [crate::Canvas], replacing half an existing
    /// wide glyph clears its other half to a space in its original style.
    pub fn draw_layer(&mut self, area: Rect, layer: &Layer, options: LayerOptions) -> Result<()> {
        // SAFETY: layer storage is independent of this exclusively borrowed
        // screen. The source and rectangle stay alive throughout the call.
        drawn(unsafe {
            ffi::tidal_layer_draw(
                layer.handle.as_ptr(),
                self.ctx.as_ptr(),
                &area,
                options.source_x,
                options.source_y,
                options.skip_spaces.into(),
            )
        })
    }
}
