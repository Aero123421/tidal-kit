//! Reconcile focus with a changing layout and route terminal input.
use crate::{check_abi, ffi, Button, Error, Event, Key, MouseKind, Rect, Result, Tidal};
use std::{ffi::c_void, ptr::NonNull};

/// One control in paint and Tab order. IDs must be unique, stable and nonzero.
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

/// Keyboard traversal, pointer hit testing and modal focus restoration.
/// Keep one router in your [crate::App]. Use the same rectangles for [Self::sync]
/// and painting. Sync again after resizing or changing the visible controls.
///
/// ```
/// use tidal_kit::{Event, FocusRegion, FocusRouter, Key, Rect, Tidal};
/// let ui = Tidal::new(30, 3)?;
/// let mut focus = FocusRouter::new(2)?;
/// focus.sync(&ui, &[
///     FocusRegion::new(1, Rect::new(0, 0, 30, 2)),
///     FocusRegion::new(2, Rect::new(0, 2, 30, 1)),
/// ], false)?;
/// let tab = Event::Key { key: Key::Tab, mods: Default::default() };
/// let routed = focus.route(tab).unwrap();
/// assert!(routed.consumed && routed.target.is_none());
/// assert_eq!(focus.current(), Some(2));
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
    pub fn sync(&mut self, ui: &Tidal, regions: &[FocusRegion], modal: bool) -> Result<()> {
        // Pass oversized inputs through so the native router also drops stale hits.
        let count = u32::try_from(regions.len()).unwrap_or(u32::MAX);
        // SAFETY: the native call only reads screen dimensions and copies the
        // bounded, repr(C) regions. Neither pointer is retained.
        let ok = unsafe {
            ffi::tidal_focus_sync(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                regions.as_ptr(),
                count,
                modal.into(),
            )
        };
        if ok == 1 {
            Ok(())
        } else {
            Err(Error::InvalidFocus)
        }
    }

    /// ID of the control that receives keyboard input, if any.
    pub fn current(&self) -> Option<u32> {
        // SAFETY: read-only query of a live router.
        id(unsafe { ffi::tidal_focus_current(self.handle.as_ptr()) })
    }

    /// Move keyboard focus to a visible enabled control in the active layer.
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
    /// to the owning editor. If you move focus during a paste, send that editor
    /// `Event::Focus(false)` and [Event::PasteEnd] directly to discard its input.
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
