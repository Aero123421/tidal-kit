//! Pointer mapping, gestures and integer step controls. No pixels feature required.
use crate::{check_abi, ffi, Axis, Error, Event, MousePixels, Rect, Result, Theme, Tidal};
use std::ptr;

/// How to handle a point outside an image pane.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MapMode {
    /// Extend the image plane in every direction.
    Free = 0,
    /// Accept points from the left and top edges up to but excluding right and bottom.
    Inside = 1,
    /// Keep captured drags within the half-open raster bounds.
    Clamp = 2,
}

/// Map a stretched raster to its final visible area. Cell coordinates are
/// absolute and pixel coordinates are local. Both have centers at n + 0.5.
/// A mapping returns None for an invalid pane or a non-finite input or
/// coordinate with magnitude above 2^40.
///
/// ```
/// use tidal_kit::{MapMode, PaneMap, Rect};
/// let map = PaneMap::new(Rect::new(2, 1, 10, 3), 40, 24);
/// assert_eq!(map.project(20., 12.), Some((7., 2.5)));
/// assert_eq!(map.unproject(7., 2.5), Some((20., 12.)));
/// assert_eq!(map.unproject_with_mode(12., 2., MapMode::Inside), None);
/// ```
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PaneMap {
    pub area: Rect,
    pub width: u32,
    pub height: u32,
}

impl PaneMap {
    /// Use the actual raster dimensions (1..=65535) and a nonempty visible
    /// cell area ending at or before 8192 on each axis.
    pub const fn new(area: Rect, width: u32, height: u32) -> Self {
        Self {
            area,
            width,
            height,
        }
    }

    /// Local raster pixels to absolute fractional cells, including off-pane points.
    pub fn project(&self, x: f64, y: f64) -> Option<(f64, f64)> {
        let mut out = [0.; 2];
        // SAFETY: C-layout map and separate two-double output live for this query.
        let ok = unsafe { ffi::tidal_pane_project(self, x, y, &mut out) };
        (ok == 1).then_some((out[0], out[1]))
    }

    /// Absolute fractional cells to local raster pixels, including off-pane points.
    pub fn unproject(&self, x: f64, y: f64) -> Option<(f64, f64)> {
        self.unproject_with_mode(x, y, MapMode::Free)
    }

    /// Like [Self::unproject] with an explicit boundary policy.
    pub fn unproject_with_mode(&self, x: f64, y: f64, mode: MapMode) -> Option<(f64, f64)> {
        let mut out = [0.; 2];
        // SAFETY: C-layout map and separate two-double output live for this query.
        let ok = unsafe { ffi::tidal_pane_unproject(self, x, y, mode as u32, &mut out) };
        (ok == 1).then_some((out[0], out[1]))
    }

    /// Map a mouse report to pixels inside this raster. Pass the optional
    /// report from [crate::App::mouse_event] or None for the cell center.
    /// Inconsistent pixel reports and non-mouse events return None.
    pub fn pointer(&self, event: Event, pixels: Option<MousePixels>) -> Option<(f64, f64)> {
        self.pointer_with_mode(event, pixels, MapMode::Inside)
    }

    /// Like [Self::pointer] with an explicit boundary policy.
    pub fn pointer_with_mode(
        &self,
        event: Event,
        pixels: Option<MousePixels>,
        mode: MapMode,
    ) -> Option<(f64, f64)> {
        let words = event.words()?.map(u32::to_le);
        let pixel = pixels.map(|p| [p.x, p.y, p.cell_width, p.cell_height]);
        let mut out = [0.; 2];
        // SAFETY: the map, six event words, optional native pixel words and
        // separate two-double output are valid throughout this call.
        let ok = unsafe {
            ffi::tidal_pane_pointer(
                self,
                &words,
                pixel.as_ref().map_or(ptr::null(), |p| p),
                mode as u32,
                &mut out,
            )
        };
        (ok == 1).then_some((out[0], out[1]))
    }
}

impl Tidal {
    /// Measure a generated raster for [crate::ImageFit::Stretch] and map its
    /// visible area. Recompute each draw. Returns None for an empty pane.
    /// If your source has a different size, use [PaneMap::new] instead.
    pub fn pane_map(&self, mut area: Rect) -> Option<PaneMap> {
        let size = self.measure_image(area)?;
        area.w = area.w.min(self.width().saturating_sub(area.x));
        area.h = area.h.min(self.height().saturating_sub(area.y));
        Some(PaneMap::new(area, size.raster_width, size.raster_height))
    }
}

/// Outcome for one [Gesture] target. This classifies input without consuming it.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum GestureResult {
    Ignored,
    /// Left press inside the target. Save the anchor if needed.
    Pressed,
    /// Motion past the drag threshold, or any subsequent held motion.
    Dragged,
    /// Released as a click. Read [Gesture::clicks] for the count.
    Clicked,
    /// Finished a drag. The release itself may be the first movement.
    Released,
    /// A hold was interrupted. Discard any preview.
    Cancelled,
}

impl GestureResult {
    fn decode(code: u32) -> Result<Self> {
        match code {
            0 => Ok(Self::Ignored),
            1 => Ok(Self::Pressed),
            2 => Ok(Self::Dragged),
            3 => Ok(Self::Clicked),
            4 => Ok(Self::Released),
            5 => Ok(Self::Cancelled),
            _ => Err(Error::InvalidGesture),
        }
    }
}

/// Classify clicks and drags on one target without timers or allocations.
/// Sync to the painted bounds and keep sending captured motion and release
/// even outside them. Use the final coordinates for both clicks and drags.
/// Supply monotonic milliseconds at event time, independent of redraws.
///
/// ```
/// use tidal_kit::{Button, Event, Gesture, GestureResult, MouseKind, Rect};
/// let mut row = Gesture::default();
/// row.sync(Rect::new(2, 1, 12, 1))?;
/// let mouse = |kind| Event::Mouse {
///     kind, button: Button::Left, x: 5, y: 1, mods: Default::default(),
/// };
/// // Two clicks in one cell. The first is reported immediately.
/// for (now, count) in [(100, 1), (320, 2)] {
///     row.handle(mouse(MouseKind::Press), now)?;
///     assert_eq!(row.handle(mouse(MouseKind::Release), now + 20)?, GestureResult::Clicked);
///     assert_eq!(row.clicks(), count);
/// }
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Clone)]
pub struct Gesture(ffi::Gesture);

impl Default for Gesture {
    /// Group clicks within 400 ms and tolerate three pixels per axis.
    fn default() -> Self {
        Self::new(400, 3)
    }
}

impl Gesture {
    /// Set the maximum release-to-press interval (zero disables grouping)
    /// and pixel tolerance per axis within a cell. Crossing a cell always
    /// starts a drag. Call [Self::sync] before the first event.
    pub fn new(repeat_ms: u32, slop_px: u16) -> Self {
        let mut state = ffi::Gesture::default();
        // SAFETY: valid output and a u16 tolerance cover every allowed input.
        let ok = unsafe { ffi::tidal_gesture_init(&mut state, repeat_ms, slop_px.into()) };
        debug_assert_eq!(ok, 1);
        Self(state)
    }

    /// True from press until release or cancellation, including during a drag.
    pub const fn held(&self) -> bool {
        self.0.held != 0
    }

    pub const fn dragging(&self) -> bool {
        self.0.dragging != 0
    }

    /// Prospective count on press, retained after a click. Counts cycle
    /// through 1, 2, 3. Zero means no click sequence or a drag in progress.
    pub const fn clicks(&self) -> u32 {
        self.0.clicks
    }

    /// Use the last painted absolute, clipped rectangle. A geometry change
    /// cancels the hold and resets click counting. Empty disables the target.
    /// Bounds must fit within 8192 per axis and at most 1,048,576 cells.
    pub fn sync(&mut self, area: Rect) -> Result<GestureResult> {
        // SAFETY: exclusive state and a C-layout rectangle live through the call.
        GestureResult::decode(unsafe { ffi::tidal_gesture_sync(&mut self.0, &area) })
    }

    /// Reset click counting and cancel a hold, for example on lost capture
    /// or replacement of the record under the pointer.
    pub fn cancel(&mut self) -> Result<GestureResult> {
        // SAFETY: exclusive access to the initialized state.
        GestureResult::decode(unsafe { ffi::tidal_gesture_cancel(&mut self.0) })
    }

    /// Classify a cell event. Keys, focus loss and paste start interrupt
    /// a hold. Keep routing the original event to its usual handler.
    pub fn handle(&mut self, event: Event, now_ms: u64) -> Result<GestureResult> {
        self.handle_with_pixels(event, None, now_ms)
    }

    /// Supply the report from [crate::App::mouse_event], or None for cell
    /// input and other events. A precision change cancels a hold. Malformed
    /// pixel reports return [Error::InvalidGesture] without changing state.
    pub fn handle_with_pixels(
        &mut self,
        event: Event,
        pixels: Option<MousePixels>,
        now_ms: u64,
    ) -> Result<GestureResult> {
        let Some(words) = event.words() else {
            return Ok(GestureResult::Ignored);
        };
        let words = words.map(u32::to_le);
        let pixel = pixels.map(|p| [p.x, p.y, p.cell_width, p.cell_height]);
        // SAFETY: exclusive state, six little-endian event words and an
        // optional native-endian pixel report. No pointers are retained.
        GestureResult::decode(unsafe {
            ffi::tidal_gesture_event(
                &mut self.0,
                &words,
                pixel.as_ref().map_or(ptr::null(), |p| p),
                now_ms,
            )
        })
    }
}

/// Redraw after any result other than [Self::Ignored].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SliderResult {
    Ignored,
    /// A live drag started or continued.
    Preview,
    /// A key, wheel step or release committed a value.
    Changed,
    /// The pre-drag value was restored.
    Cancelled,
}

impl SliderResult {
    fn decode(code: u32) -> Result<Self> {
        match code {
            0 => Ok(Self::Ignored),
            1 => Ok(Self::Preview),
            2 => Ok(Self::Changed),
            3 => Ok(Self::Cancelled),
            _ => Err(Error::InvalidSlider),
        }
    }
}

/// Integer steps from zero through an inclusive maximum. Keep one slider
/// per control. Route keyboard events to the focused slider, and forward
/// captured pointer events even when they leave its track.
///
/// ```
/// use tidal_kit::{Axis, Event, Key, Slider, SliderResult, Theme, Tidal};
/// let mut ui = Tidal::new(21, 1)?;
/// let mut volume = Slider::new(100, 40)?;
/// let track = ui.area();
/// volume.draw(&mut ui, track, Axis::Columns, true, Theme::default())?;
/// let page = Event::Key { key: Key::PageUp, mods: Default::default() };
/// assert_eq!(volume.handle(page)?, SliderResult::Changed);
/// assert_eq!(volume.fraction(), 0.5);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Clone)]
pub struct Slider(ffi::Slider);

impl Slider {
    /// Maximum must be in 1..=2_147_483_647. The default page is one
    /// tenth of the maximum rounded up.
    pub fn new(maximum: u32, value: u32) -> Result<Self> {
        Self::with_page(maximum, value, 0)
    }

    /// Value and page must not exceed the maximum. Zero page selects the default.
    pub fn with_page(maximum: u32, value: u32, page: u32) -> Result<Self> {
        check_abi()?;
        let mut state = ffi::Slider::default();
        // SAFETY: writable C-layout state. Expose it only after successful init.
        if unsafe { ffi::tidal_slider_init(&mut state, maximum, value, page) } != 1 {
            return Err(Error::InvalidSlider);
        }
        Ok(Self(state))
    }

    pub const fn maximum(&self) -> u32 {
        self.0.maximum
    }

    /// Current step, including a live drag preview.
    pub const fn value(&self) -> u32 {
        self.0.value
    }

    /// The current step as a fraction of the maximum, in 0..=1.
    pub fn fraction(&self) -> f64 {
        f64::from(self.value()) / f64::from(self.maximum())
    }

    pub const fn page(&self) -> u32 {
        self.0.page
    }

    pub const fn dragging(&self) -> bool {
        self.0.dragging != 0
    }

    /// Replace the value and abandon any drag. Out-of-range values leave state intact.
    pub fn set(&mut self, value: u32) -> Result<()> {
        // SAFETY: exclusive access to initialized slider state.
        if unsafe { ffi::tidal_slider_set(&mut self.0, value) } != 1 {
            return Err(Error::InvalidSlider);
        }
        Ok(())
    }

    /// Publish a visible track for custom drawing. The area must fit within
    /// 8192 on each axis and at most 1,048,576 cells. Empty disables pointer
    /// input. A geometry change cancels an active drag.
    pub fn sync(&mut self, area: Rect, axis: Axis) -> Result<SliderResult> {
        // SAFETY: exclusive state and a borrowed C-layout rectangle.
        SliderResult::decode(unsafe { ffi::tidal_slider_sync(&mut self.0, &area, axis as u32) })
    }

    /// Clip, synchronize and paint. Columns increase rightward and rows
    /// upward. Focus affects styling only. Forward focus loss to [Self::handle].
    pub fn draw(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        axis: Axis,
        focused: bool,
        theme: Theme,
    ) -> Result<SliderResult> {
        // SAFETY: both mutable objects are exclusive. The native call reads
        // the area and theme without retaining them.
        SliderResult::decode(unsafe {
            ffi::tidal_slider_draw(
                &mut self.0,
                ui.ctx.as_ptr(),
                &area,
                axis as u32,
                focused.into(),
                &theme,
            )
        })
    }

    /// Roll back an active drag, for example on lost capture.
    pub fn cancel(&mut self) -> Result<SliderResult> {
        // SAFETY: exclusive access to initialized slider state.
        SliderResult::decode(unsafe { ffi::tidal_slider_cancel(&mut self.0) })
    }

    /// Arrows and wheel move one step. Shift+arrows and Page Up/Down move
    /// one page. Home/End jump to either limit. A left release commits even
    /// outside the track. Escape and focus loss undo an active drag.
    pub fn handle(&mut self, event: Event) -> Result<SliderResult> {
        self.handle_with_pixels(event, None)
    }

    /// Pass the optional report from [crate::App::mouse_event]. Changing
    /// pixel scale during a drag rolls it back. Pass None for other events.
    pub fn handle_with_pixels(
        &mut self,
        event: Event,
        pixels: Option<MousePixels>,
    ) -> Result<SliderResult> {
        let Some(words) = event.words() else {
            return Ok(SliderResult::Ignored);
        };
        let words = words.map(u32::to_le);
        let pixel = pixels.map(|p| [p.x, p.y, p.cell_width, p.cell_height]);
        // SAFETY: exclusive state, six little-endian event words and an
        // optional four-word native-endian pixel record. Nothing is retained.
        SliderResult::decode(unsafe {
            ffi::tidal_slider_event(
                &mut self.0,
                &words,
                pixel.as_ref().map_or(ptr::null(), |p| p),
            )
        })
    }
}
