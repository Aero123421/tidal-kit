//! Chronological Braille traces and interactive sample selection.
use super::{check_abi, ffi, Attrs, Error, Event, MousePixels, Rect, Result, Style, Tidal};
use std::{ops::Range, ptr};

/// Paint options for [Tidal::trace] and [Brush::draw]. Use the same extent
/// for lanes that share a vertical scale.
#[derive(Debug, Clone, PartialEq)]
pub struct TraceOptions {
    /// Finite (minimum, maximum), or None to fit the finite samples.
    /// Values outside the extent are clipped. Equal bounds center the line.
    pub extent: Option<(f32, f32)>,
    /// Half-open sample indices, clipped to the source. [Brush::draw]
    /// validates this range but replaces it with the current selection.
    pub highlight: Option<Range<usize>>,
    pub style: Style,
    /// Covers the whole selected band including gaps. Defaults to reverse video.
    pub selected: Style,
}

impl Default for TraceOptions {
    fn default() -> Self {
        let style = Style::new(0x69e1e5, 0x0b0e18);
        Self {
            extent: None,
            highlight: None,
            style,
            selected: style.with(Attrs::REVERSE),
        }
    }
}

// The native side clips to the sample count (at most 2^20). Preserve order
// errors before saturation, including when both ends exceed u32::MAX.
fn bounds(range: Option<Range<usize>>) -> Result<(u32, u32)> {
    let r = range.unwrap_or_default();
    if r.start > r.end {
        return Err(Error::InvalidTrace);
    }
    let word = |n| u32::try_from(n).unwrap_or(u32::MAX);
    Ok((word(r.start), word(r.end)))
}

impl Tidal {
    /// Replace a clipped area with a Braille line through evenly timed samples.
    /// NaN and infinities break the line. Dense columns retain the peaks of
    /// each finite run. Borrows up to 1,048,576 samples for this call only.
    ///
    /// The requested rectangle must fit within 8192 × 8192 and contain at
    /// most 1,048,576 cells. Use 24-bit RGB and ordered bounds. Invalid
    /// input returns [Error::InvalidTrace] without drawing.
    pub fn trace(
        &mut self,
        area: Rect,
        values: &[f32],
        options: TraceOptions,
    ) -> Result<TracePlot> {
        self.draw_trace(area, values, options, None)
    }

    fn draw_trace(
        &mut self,
        area: Rect,
        values: &[f32],
        options: TraceOptions,
        brush: Option<&mut Brush>,
    ) -> Result<TracePlot> {
        if values.len() > TracePlot::MAX_SAMPLES {
            return Err(Error::InvalidTrace);
        }
        let (first, end) = bounds(options.highlight)?;
        let (min, max) = options.extent.unwrap_or_default();
        let opts = ffi::TraceOptions {
            fg: options.style.fg,
            bg: options.style.bg,
            attrs: options.style.attrs.0,
            selected_fg: options.selected.fg,
            selected_bg: options.selected.bg,
            selected_attrs: options.selected.attrs.0,
            first,
            end,
            has_extent: options.extent.is_some().into(),
            min,
            max,
        };
        let mut plot = TracePlot::default();
        // SAFETY: the slice is bounded and borrowed only during this call.
        // Screen, optional brush and C-layout output are exclusively borrowed.
        let ok = unsafe {
            ffi::tidal_trace_draw(
                self.ctx.as_ptr(),
                &area,
                values.as_ptr(),
                values.len() as u32,
                &opts,
                brush.map_or(ptr::null_mut(), |b| b),
                &mut plot,
            )
        };
        if ok != 1 {
            return Err(Error::InvalidTrace);
        }
        Ok(plot)
    }
}

/// Geometry from one draw, independent of the samples and screen. Coordinates
/// are absolute, zero-based cells or Braille dots (2 × 4 per cell).
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct TracePlot {
    pub area: Rect,
    pub count: u32,
    has_extent: u32,
    min: f32,
    max: f32,
}

impl TracePlot {
    pub const MAX_SAMPLES: usize = 1 << 20;

    /// The scale used for drawing. Automatic scaling needs a visible area
    /// and at least one finite sample. Hits still work over gaps.
    pub fn extent(&self) -> Option<(f32, f32)> {
        (self.has_extent != 0).then_some((self.min, self.max))
    }

    /// Half-open sample range under a cell.
    pub fn at(&self, x: u32, y: u32) -> Option<Range<usize>> {
        self.hit(x, y, false)
    }

    /// Sample range under a dot. Both halves of a single-sample cell hit it.
    pub fn dot_at(&self, x: u32, y: u32) -> Option<Range<usize>> {
        self.hit(x, y, true)
    }

    fn hit(&self, x: u32, y: u32, dots: bool) -> Option<Range<usize>> {
        let mut out = [0; 2];
        // SAFETY: the borrowed plot and two-word output are disjoint.
        let ok = unsafe { ffi::tidal_trace_hit(self, x, y, dots.into(), &mut out) };
        (ok == 1).then_some(out[0] as usize..out[1] as usize)
    }

    /// Cell rectangle for a single sample.
    pub fn band(&self, index: usize) -> Option<Rect> {
        self.selection(index..index.checked_add(1)?)
    }

    /// Cell rectangle covering all columns touched by a source range.
    pub fn selection(&self, range: Range<usize>) -> Option<Rect> {
        let (first, end) = bounds(Some(range)).ok()?;
        let mut out = Rect::default();
        // SAFETY: the borrowed plot and writable rectangle are disjoint.
        let ok = unsafe { ffi::tidal_trace_band(self, first, end, &mut out) };
        (ok == 1).then_some(out)
    }

    /// Project an in-range sample to absolute Braille dot coordinates.
    pub fn dot(&self, index: usize, value: f32) -> Option<(u32, u32)> {
        let index = u32::try_from(index).ok()?;
        let mut out = [0; 2];
        // SAFETY: the borrowed plot and two-word output are disjoint.
        let ok = unsafe { ffi::tidal_trace_dot(self, index, value, &mut out) };
        (ok == 1).then_some((out[0], out[1]))
    }

    /// Value at the center of an absolute cell row.
    pub fn value_at(&self, y: u32) -> Option<f32> {
        self.value(y, false)
    }

    /// Value at an absolute Braille dot row.
    pub fn value_at_dot(&self, y: u32) -> Option<f32> {
        self.value(y, true)
    }

    fn value(&self, y: u32, dots: bool) -> Option<f32> {
        let mut out = 0.;
        // SAFETY: the borrowed plot and output float are disjoint.
        let ok = unsafe { ffi::tidal_trace_value(self, y, dots.into(), &mut out) };
        (ok == 1).then_some(out)
    }
}

/// Redraw after any result other than [Ignored](Self::Ignored).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum BrushResult {
    Ignored,
    /// A pointer drag started or continued.
    Preview,
    /// A navigation key or release committed the selection.
    Changed,
    /// The previous selection was restored.
    Cancelled,
}

impl BrushResult {
    fn decode(code: u32) -> Result<Self> {
        match code {
            0 => Ok(Self::Ignored),
            1 => Ok(Self::Preview),
            2 => Ok(Self::Changed),
            3 => Ok(Self::Cancelled),
            _ => Err(Error::InvalidTrace),
        }
    }
}

/// Allocation-free range selection. Keep one brush per timeline across frames.
/// Call [Self::draw] or [Self::sync] before input. Reset the brush when replacing
/// the source or map its indices to the new timeline.
///
/// ```
/// use tidal_kit::{Brush, Event, Key, Rect, Tidal, TraceOptions};
/// let mut ui = Tidal::new(12, 4)?;
/// let samples = [2., 7., f32::NAN, 3.];
/// let mut brush = Brush::default();
/// brush.draw(&mut ui, Rect::new(0, 0, 12, 2), &samples, TraceOptions::default())?;
/// brush.handle(Event::Key { key: Key::End, mods: Default::default() })?;
/// assert_eq!(&samples[brush.range().unwrap()], &[3.]);
/// // Mirror the selection on another lane.
/// let options = TraceOptions { highlight: brush.range(), ..Default::default() };
/// ui.trace(Rect::new(0, 2, 12, 2), &[0., 1., 2., 1.], options)?;
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[repr(C)]
#[derive(Default, Clone)]
pub struct Brush {
    first: u32,
    end: u32,
    cursor: u32,
    dragging: u32,
    reserved: [u32; 12],
}

impl Brush {
    /// Half-open source indices including any live drag preview.
    pub fn range(&self) -> Option<Range<usize>> {
        (self.first < self.end).then_some(self.first as usize..self.end as usize)
    }

    /// The moving end of the selection, as a sample index.
    pub fn cursor(&self) -> Option<usize> {
        (self.first < self.end).then_some(self.cursor as usize)
    }

    /// Keep routing captured pointer events while a preview is active.
    pub fn dragging(&self) -> bool {
        self.dragging != 0
    }

    /// Synchronize with the clipped pane and draw with the brush's highlight.
    pub fn draw(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        values: &[f32],
        options: TraceOptions,
    ) -> Result<TracePlot> {
        ui.draw_trace(area, values, options, Some(self))
    }

    /// Publish hit geometry without drawing. A change of area or count rolls
    /// back an active drag and clamps committed endpoints to the new source.
    pub fn sync(&mut self, area: Rect, count: usize) -> Result<()> {
        if count > TracePlot::MAX_SAMPLES {
            return Err(Error::InvalidTrace);
        }
        check_abi()?;
        // SAFETY: exclusive brush, checked count and a borrowed rectangle.
        match unsafe { ffi::tidal_brush_sync(self, &area, count as u32) } {
            1 => Ok(()),
            _ => Err(Error::InvalidTrace),
        }
    }

    /// Replace the selection after sync or draw, clipping to the current
    /// source. None or an empty range clears the selection.
    pub fn set(&mut self, range: Option<Range<usize>>) -> Result<()> {
        let (first, end) = bounds(range)?;
        // SAFETY: exclusive brush and ordered scalar endpoints.
        match unsafe { ffi::tidal_brush_set(self, first, end) } {
            1 => Ok(()),
            _ => Err(Error::InvalidTrace),
        }
    }

    /// Like [Self::set], retaining the active end of a rebased selection.
    /// For a right-to-left selection pass `true` to put the cursor at the
    /// first sample. Shift+arrows then extend from that end.
    pub fn set_directional(&mut self, range: Option<Range<usize>>, reverse: bool) -> Result<()> {
        let (first, end) = bounds(range)?;
        // SAFETY: exclusive brush, ordered endpoints and a 0/1 direction.
        match unsafe { ffi::tidal_brush_set_directional(self, first, end, reverse.into()) } {
            1 => Ok(()),
            _ => Err(Error::InvalidTrace),
        }
    }

    /// Roll back a drag on lost capture. No effect outside a drag.
    pub fn cancel(&mut self) -> Result<BrushResult> {
        // SAFETY: exclusive access to initialized brush state.
        BrushResult::decode(unsafe { ffi::tidal_brush_cancel(self) })
    }

    /// Left and Right collapse or step, Home and End jump, Page keys move
    /// by a tenth and Shift extends. Forward left-button drags even outside
    /// the pane. Escape and focus loss roll back an active drag.
    pub fn handle(&mut self, event: Event) -> Result<BrushResult> {
        self.handle_with_pixels(event, None)
    }

    /// Pass the optional report from [crate::App::mouse_event] to resolve
    /// the left or right dot column. A pixel-width change cancels a drag.
    /// Use None on other events. Inconsistent cell and pixel coordinates
    /// return [Error::InvalidTrace] without changing the selection.
    pub fn handle_with_pixels(
        &mut self,
        event: Event,
        pixels: Option<MousePixels>,
    ) -> Result<BrushResult> {
        let Some(words) = event.words() else {
            return Ok(BrushResult::Ignored);
        };
        let words = words.map(u32::to_le);
        let pixel = pixels.map(|p| [p.x, p.y, p.cell_width, p.cell_height]);
        // SAFETY: exclusive state, six little-endian event words and an
        // optional four-word native-endian pixel record. Nothing is retained.
        BrushResult::decode(unsafe {
            ffi::tidal_brush_event(self, &words, pixel.as_ref().map_or(ptr::null(), |p| p))
        })
    }
}
