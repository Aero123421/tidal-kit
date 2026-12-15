//! Place anchored overlays and route input to visible controls.
use crate::{
    check_abi, ffi, Button, ButtonState, Error, Event, Key, MouseKind, Rect, Result, Tidal,
};
use std::{ffi::c_void, ptr::NonNull};

/// Edge of the visible anchor beside which the popup appears.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PopupSide {
    Below = 0,
    Above = 1,
    RightOf = 2,
    LeftOf = 3,
}

/// Horizontal alignment for above/below and vertical alignment for left/right.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PopupAlign {
    Start = 0,
    Center = 1,
    End = 2,
}

/// Which sides [place_popup] may try. The largest visible area wins.
/// Equal areas favor the first candidate.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PopupPolicy {
    /// Try the preferred side, then its opposite.
    Flip = 0,
    /// Also try right then left for a vertical preference, or below then
    /// above for a horizontal preference.
    Around = 1,
    /// Stay on the requested side even if another would fit better.
    FixedSide = 2,
}

/// Desired size and placement in terminal cells.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct PopupOptions {
    pub width: u32,
    pub height: u32,
    pub side: PopupSide,
    pub align: PopupAlign,
    /// Minimum space between anchor and popup.
    pub gap: u32,
    pub policy: PopupPolicy,
}

impl PopupOptions {
    /// Start below the anchor, left aligned, with no gap. Flip if useful.
    pub const fn new(width: u32, height: u32) -> Self {
        Self {
            width,
            height,
            side: PopupSide::Below,
            align: PopupAlign::Start,
            gap: 0,
            policy: PopupPolicy::Flip,
        }
    }
}

/// Visible popup rectangle and the side chosen for this frame.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Popup {
    pub area: Rect,
    pub side: PopupSide,
}

/// Place a menu or tooltip beside the visible part of an anchor. Pass both
/// rectangles in absolute cells from the current layout. They must end at
/// or before boundary 8192. Requested width, height and gap are at most 8192.
/// Returns None for an invisible anchor, a zero size or no room.
/// This does not paint, change focus or dismiss a popup.
///
/// ```
/// use tidal_kit::{place_popup, PopupOptions, PopupSide, Rect, Tidal, Track::*};
/// let ui = Tidal::new(24, 8)?;
/// let [_, toolbar] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
/// let [_, button] = ui.columns(toolbar, 0, [Flex(1), Fixed(6)])?;
/// let menu = place_popup(ui.area(), button, PopupOptions::new(12, 3))?.unwrap();
/// assert_eq!(menu.side, PopupSide::Above);
/// assert_eq!(menu.area, Rect::new(12, 4, 12, 3));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn place_popup(bounds: Rect, anchor: Rect, options: PopupOptions) -> Result<Option<Popup>> {
    check_abi()?;
    let mut out = ffi::Popup::default();
    // SAFETY: the inputs have C layout with u32 fields and discriminants.
    // The independent output stores a raw word until the side is validated.
    if unsafe { ffi::tidal_place_popup(&bounds, &anchor, &options, &mut out) } != 1 {
        return Err(Error::InvalidPopup);
    }
    if out.area.w == 0 || out.area.h == 0 {
        return Ok(None);
    }
    let side = match out.side {
        0 => PopupSide::Below,
        1 => PopupSide::Above,
        2 => PopupSide::RightOf,
        3 => PopupSide::LeftOf,
        _ => return Err(Error::InvalidPopup),
    };
    Ok(Some(Popup {
        area: out.area,
        side,
    }))
}

/// One control in paint order, which also sets Tab order for keyboard controls.
/// IDs must be unique, stable and nonzero.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[must_use]
pub struct FocusRegion {
    pub id: u32,
    pub area: Rect,
    flags: u32,
}

impl FocusRegion {
    pub const fn new(id: u32, area: Rect) -> Self {
        Self { id, area, flags: 0 }
    }

    /// Skip this control during traversal and block clicks through it.
    pub const fn disabled(mut self) -> Self {
        self.flags |= 1;
        self
    }

    /// Keep receiving drag motion and release outside the initial left press.
    pub const fn capture(mut self) -> Self {
        self.flags |= 2;
        self
    }

    /// Make this a child of the active dialog.
    pub const fn modal(mut self) -> Self {
        self.flags |= 4;
        self
    }

    /// Accept pointer events without taking keyboard focus. Tab skips this
    /// region and [FocusRouter::set] rejects it. Combine with [Self::capture]
    /// for press feedback and release-inside confirmation. Changing keyboard
    /// owner or modal scope cancels a pending click.
    ///
    /// Provide an equivalent keyboard shortcut, even if the hint is hidden.
    /// Clicking this F1 hint keeps the search field focused.
    ///
    /// ```
    /// use tidal_kit::{Event, FocusRegion, FocusRouter, Hint, Key, Rect, Tidal};
    /// let mut ui = Tidal::new(24, 2)?;
    /// let mut focus = FocusRouter::new(2)?;
    /// let bar = Rect::new(0, 1, 24, 1);
    /// let layout = ui.hints(bar, &[Hint::new("F1", "Help")], Default::default())?;
    /// let span = layout.spans()[0];
    /// let help = Rect::new(bar.x + span.x, bar.y, span.width, 1);
    /// focus.sync(&ui, &[
    ///     FocusRegion::new(1, Rect::new(0, 0, 24, 1)),
    ///     FocusRegion::new(2, help).pointer_only().capture(),
    /// ], false)?;
    /// let f1 = Event::Key { key: Key::Function(1), mods: Default::default() };
    /// let mut show_help = |event| {
    ///     let routed = focus.route(event).unwrap();
    ///     focus.confirmed() == Some(2) || (routed.target == Some(1) && event == f1)
    /// };
    /// assert!(show_help(f1));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub const fn pointer_only(mut self) -> Self {
        self.flags |= 8;
        self
    }
}

/// A routed event. First deliver the original event to [Self::target], even
/// when [Self::consumed] is true. Only then consider application shortcuts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FocusResult {
    /// Unchanged input, with absolute coordinates for built-in widgets.
    pub event: Event,
    pub target: Option<u32>,
    /// Keyboard focus after routing.
    pub focused: Option<u32>,
    /// Pointer capture after routing.
    pub captured: Option<u32>,
    /// Suppress fallback handling such as global shortcuts.
    pub consumed: bool,
    /// True for a mouse event within the target's clipped rectangle.
    pub inside: bool,
    /// Target-local, clamped mouse coordinates for custom controls.
    pub x: u32,
    pub y: u32,
}

impl FocusResult {
    /// For a button, recognize unmodified Enter, Space or a left press inside it.
    /// To let users drag away to cancel, use [FocusRouter::confirmed] instead.
    pub fn activates(&self, id: u32) -> bool {
        self.target == Some(id)
            && match self.event {
                Event::Key {
                    key: Key::Enter | Key::Character(' '),
                    mods,
                } => mods == Default::default(),
                Event::Mouse {
                    kind: MouseKind::Press,
                    button: Button::Left,
                    ..
                } => self.inside,
                _ => false,
            }
    }
}

fn id(raw: u32) -> Option<u32> {
    (raw != 0).then_some(raw)
}

/// Visibility of a centered button label after clipping and registered overlays.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Caption {
    /// No complete non-space glyph remains, or the target is unavailable.
    Hidden,
    /// At least one complete non-space glyph remains, but some text is missing.
    Partial,
    /// The entire label is exposed.
    Full,
}

/// Keyboard traversal, pointer hit testing and modal focus restoration.
/// Keep one router in your [crate::App]. Use the same rectangles for [Self::sync]
/// and painting. Sync again after resizing or changing the visible controls.
///
/// ```
/// use tidal_kit::{Button, Caption, Event, FocusRegion, FocusRouter, Key, MouseKind, Rect, Tidal};
/// let ui = Tidal::new(30, 3)?;
/// let mut focus = FocusRouter::new(2)?;
/// focus.sync(&ui, &[
///     FocusRegion::new(1, Rect::new(0, 0, 30, 2)),
///     FocusRegion::new(2, Rect::new(0, 2, 30, 1)).capture(),
/// ], false)?;
/// let tab = Event::Key { key: Key::Tab, mods: Default::default() };
/// let routed = focus.route(tab).unwrap();
/// assert!(routed.consumed && routed.target.is_none());
/// assert_eq!(focus.current(), Some(2));
/// let mouse = |kind| Event::Mouse {
///     kind, button: Button::Left, x: 1, y: 2, mods: Default::default(),
/// };
/// focus.route(mouse(MouseKind::Press)).unwrap();
/// assert_eq!(focus.pressed(), Some(2));
/// assert_eq!(focus.confirmed(), None);
/// focus.route(mouse(MouseKind::Release)).unwrap();
/// assert_eq!(focus.confirmed(), Some(2));
/// assert_eq!(focus.button_caption(2, "Delete"), Caption::Full);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct FocusRouter {
    handle: NonNull<c_void>,
}

impl Drop for FocusRouter {
    fn drop(&mut self) {
        // SAFETY: this is the only owner of the native router.
        unsafe { ffi::tidal_focus_destroy(self.handle.as_ptr()) }
    }
}

impl FocusRouter {
    /// Maximum number of open dialogs in a [Self::sync_path] call.
    pub const MAX_DEPTH: usize = 16;

    /// Reserve room for 1..=1024 regions, including dialog controls.
    pub fn new(capacity: usize) -> Result<Self> {
        if !(1..=1024).contains(&capacity) {
            return Err(Error::InvalidFocus);
        }
        check_abi()?;
        // SAFETY: capacity fits in u32. Null indicates allocation failure.
        let handle = NonNull::new(unsafe { ffi::tidal_focus_create(capacity as u32) })
            .ok_or(Error::Allocation)?;
        Ok(Self { handle })
    }

    /// Rebuild hit testing in paint order. Later regions win overlaps.
    /// Areas are clipped to the grid. A modal frame admits only regions
    /// marked with [FocusRegion::modal], even if none are visible. Closing it
    /// restores the previous focus if possible. Omit all modal regions
    /// when `modal` is false. Invalid input clears routing.
    ///
    /// Resizing to a different size or dropping the surface retires its
    /// targets until the next sync. A press cannot carry over to another
    /// surface, even with matching IDs and rectangles.
    pub fn sync(&mut self, ui: &Tidal, regions: &[FocusRegion], modal: bool) -> Result<()> {
        self.sync_path(ui, regions, if modal { &[1] } else { &[] })
    }

    /// Rebuild a nested dialog layout. Supply all open dialog IDs in order
    /// from outermost to innermost. The empty path is the base screen.
    /// [Self::sync] with `true` is equivalent to the single path `&[1]`.
    ///
    /// Use up to [Self::MAX_DEPTH] distinct nonzero IDs. Mark only controls
    /// on the top dialog with [FocusRegion::modal]. Keep its path even if
    /// all controls are clipped. Popping restores the previous eligible
    /// focus. Replacing a dialog with a different ID starts it fresh.
    /// Call [Self::invalidate] when transitioning, before the next draw.
    /// Invalid paths or regions clear routing and saved focus.
    pub fn sync_path(
        &mut self,
        ui: &Tidal,
        regions: &[FocusRegion],
        modal_ids: &[u32],
    ) -> Result<()> {
        // Pass oversized inputs through so the native router also drops stale hits.
        let count = u32::try_from(regions.len()).unwrap_or(u32::MAX);
        let depth = u32::try_from(modal_ids.len()).unwrap_or(u32::MAX);
        let router = self.handle.as_ptr();
        let ctx = ui.ctx.as_ptr();
        // SAFETY: both slices are borrowed for this call only. The native
        // router copies the IDs and regions and retains a surface lifetime token.
        let ok = unsafe {
            match modal_ids {
                [] | [1] => ffi::tidal_focus_sync(router, ctx, regions.as_ptr(), count, depth),
                _ => ffi::tidal_focus_sync_path(
                    router,
                    ctx,
                    regions.as_ptr(),
                    count,
                    modal_ids.as_ptr(),
                    depth,
                ),
            }
        };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::InvalidFocus)
        }
    }

    /// Stop routing to stale controls when changing documents or opening or
    /// closing a dialog. Request a redraw and call [Self::sync] during it.
    /// Until then, [Self::route] consumes valid events without a target.
    /// The router keeps the focus preference and modal scope, but drops
    /// capture, confirmation and any paste in progress. If an editor has
    /// already received paste bytes, discard its prefix as in [Self::route].
    ///
    /// Has no effect before a successful sync or after a failed one. This
    /// leaves the terminal input queue and application shortcuts untouched.
    pub fn invalidate(&mut self) {
        // SAFETY: the live router is exclusively borrowed for this call.
        unsafe { ffi::tidal_focus_invalidate(self.handle.as_ptr()) }
    }

    /// ID of the control that receives keyboard input, if any.
    pub fn current(&self) -> Option<u32> {
        // SAFETY: read-only query of a live router.
        id(unsafe { ffi::tidal_focus_current(self.handle.as_ptr()) })
    }

    /// Read the visual state for [Tidal::button_state] or [Tidal::checkbox]
    /// after [Self::sync]. Unregistered, hidden or disabled controls are
    /// [ButtonState::Disabled]. Register a [FocusRegion::capture] region for
    /// press feedback and redraw when [Self::pressed] changes.
    pub fn button_state(&self, id: u32) -> ButtonState {
        if self.pressed() == Some(id) {
            ButtonState::Pressed
        } else if self.current() == Some(id) {
            ButtonState::Focused
        } else if self.bounds(id).is_some_and(|r| r.w > 0 && r.h > 0) {
            ButtonState::Normal
        } else {
            ButtonState::Disabled
        }
    }

    /// Pointer capture owner, even while dragging outside the region.
    /// Check after [Self::sync] or [Self::route] to cancel a control's
    /// unfinished drag when it no longer receives events.
    pub fn captured(&self) -> Option<u32> {
        // SAFETY: read-only query of a live router.
        id(unsafe { ffi::tidal_focus_captured(self.handle.as_ptr()) })
    }

    /// Captured ID while the left button is held over an exposed cell of
    /// that control. Dragging out hides this feedback and returning restores it.
    pub fn pressed(&self) -> Option<u32> {
        // SAFETY: read-only query of a live router.
        id(unsafe { ffi::tidal_focus_pressed(self.handle.as_ptr()) })
    }

    /// Target of plain Enter or Space, or a left release over the originally
    /// pressed control. Mouse confirmation requires [FocusRegion::capture].
    /// Blur, a key, paste, lost capture, covering the press point or changing
    /// the clipped bounds cancels a pending mouse confirmation.
    ///
    /// Compare with your button ID immediately after [Self::route] returns
    /// `Some`, before the next event, [Self::sync] or [Self::set]. Other
    /// controls can also confirm. Reading this value does not consume it.
    pub fn confirmed(&self) -> Option<u32> {
        // SAFETY: read-only query of a live router.
        id(unsafe { ffi::tidal_focus_confirmed(self.handle.as_ptr()) })
    }

    /// Check visibility using the original label passed to [Tidal::button_state].
    /// This uses geometry only. Register every covering region in paint order
    /// with [Self::sync]. Padding or a truncation mark alone, disabled or stale
    /// targets and labels over 1 MiB all yield [Caption::Hidden].
    ///
    /// For irreversible actions require both [Self::confirmed] for the right
    /// ID and [Caption::Full] immediately after routing the event.
    pub fn button_caption(&self, id: u32, label: &str) -> Caption {
        let Ok(len) = crate::size(label) else {
            return Caption::Hidden;
        };
        // SAFETY: read-only query. Native code borrows the checked UTF-8 slice
        // only for the duration of this call.
        match unsafe {
            ffi::tidal_focus_button_caption(self.handle.as_ptr(), id, label.as_ptr(), len)
        } {
            1 => Caption::Partial,
            2 => Caption::Full,
            _ => Caption::Hidden,
        }
    }

    /// Topmost active control at an absolute cell. A disabled region
    /// blocks controls below it. Ignores pointer capture and leaves focus
    /// unchanged. Use [Self::route] to deliver the actual event.
    pub fn hit(&self, x: u32, y: u32) -> Option<u32> {
        // SAFETY: read-only query of a live router with scalar coordinates.
        id(unsafe { ffi::tidal_focus_hit(self.handle.as_ptr(), x, y) })
    }

    /// Preview where an arrow would move focus, without changing the router.
    /// Uses the clipped bounds from [Self::sync]. Only keyboard controls in
    /// the active scope beyond the requested edge are candidates. Overlap
    /// on the other axis wins, then the shortest distance between edges,
    /// smallest center offset on the other axis and earliest registration.
    /// Returns None for other keys, stale geometry,
    /// missing focus or no neighbor. There is no wraparound.
    pub fn neighbor(&self, code: Key) -> Option<u32> {
        let (code, _) = code.encode()?;
        // SAFETY: read-only query of a live router. The key code is a native scalar.
        id(unsafe { ffi::tidal_focus_neighbor(self.handle.as_ptr(), code) })
    }

    /// Focus the [Self::neighbor] with [Self::set]. Returns false without
    /// changing state if no move is possible. [Self::route] leaves arrows
    /// to the target, so editors and sliders retain their own navigation.
    ///
    /// ```
    /// use tidal_kit::{Event, FocusRegion, FocusRouter, Key, Rect, Tidal};
    /// let ui = Tidal::new(18, 1)?;
    /// let mut focus = FocusRouter::new(2)?;
    /// focus.sync(&ui, &[
    ///     FocusRegion::new(1, Rect::new(0, 0, 8, 1)),
    ///     FocusRegion::new(2, Rect::new(10, 0, 8, 1)),
    /// ], false)?;
    /// let event = Event::Key { key: Key::Right, mods: Default::default() };
    /// let routed = focus.route(event).unwrap();
    /// // Only the toolbar buttons use plain arrows for focus.
    /// if let (Some(1 | 2), Event::Key { key, mods }) = (routed.target, routed.event) {
    ///     if mods == Default::default() {
    ///         focus.move_focus(key);
    ///     }
    /// }
    /// assert_eq!(focus.current(), Some(2));
    /// assert_eq!(focus.neighbor(Key::Right), None);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn move_focus(&mut self, code: Key) -> bool {
        self.neighbor(code).is_some_and(|target| self.set(target))
    }

    /// Focus a visible, enabled keyboard control in the active layer.
    pub fn set(&mut self, id: u32) -> bool {
        // SAFETY: exclusive access to the live router.
        unsafe { ffi::tidal_focus_set(self.handle.as_ptr(), id) == 1 }
    }

    /// Clipped rectangle of an active, enabled control.
    pub fn bounds(&self, id: u32) -> Option<Rect> {
        let mut area = Rect::default();
        // SAFETY: the output rectangle lives through the query.
        let ok = unsafe { ffi::tidal_focus_bounds(self.handle.as_ptr(), id, &mut area) };
        (ok == 1).then_some(area)
    }

    /// Route each event once after syncing. Returns None before a valid sync.
    /// Plain Tab and Shift+Tab move focus. Unknown or
    /// invalid events return None without changing state. Forward a whole paste
    /// to the owning editor. If routing changes during a paste, call
    /// [crate::Field::cancel_paste] or [crate::TextArea::cancel_paste] on
    /// the original editor. For a picker send it `Event::Focus(false)` and
    /// [Event::PasteEnd] directly to discard its input.
    pub fn route(&mut self, event: Event) -> Option<FocusResult> {
        let words = event.words()?.map(u32::to_le);
        let mut out = ffi::FocusResult::default();
        // SAFETY: six aligned words and a disjoint native result live for this call.
        let ok = unsafe { ffi::tidal_focus_event(self.handle.as_ptr(), words.as_ptr(), &mut out) };
        (ok == 1).then_some(FocusResult {
            event,
            target: id(out.target),
            focused: id(out.focused),
            captured: id(out.captured),
            consumed: out.consumed != 0,
            inside: out.inside != 0,
            x: out.x,
            y: out.y,
        })
    }
}
