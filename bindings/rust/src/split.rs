//! Interactive layout for a pair of panes sharing one divider.
use crate::{check_abi, ffi, Error, Event, Rect, Result};

/// Direction of the tracks in a layout.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Axis {
    /// Left and right panes with a vertical divider.
    Columns = 0,
    /// Top and bottom panes with a horizontal divider.
    Rows = 1,
}

/// Which pane fills the area when the two minima and divider do not fit.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NarrowPane {
    First = 0,
    Second = 1,
}

/// Constraints in cells along the chosen axis. Defaults to two columns,
/// a one-cell minimum on each side and a 50% share for the first pane.
/// When space runs out, the first pane stays visible by default.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SplitOptions {
    pub axis: Axis,
    /// Minimum width or height of the first pane, 1..=8192.
    pub min_first: u32,
    /// Minimum width or height of the second pane, 1..=8192.
    pub min_second: u32,
    /// Initial share of the space left after the divider, 1..=99 percent.
    pub initial_percent: u8,
    pub narrow: NarrowPane,
}

impl Default for SplitOptions {
    fn default() -> Self {
        Self {
            axis: Axis::Columns,
            min_first: 1,
            min_second: 1,
            initial_percent: 50,
            narrow: NarrowPane::First,
        }
    }
}

/// Absolute cell rectangles for painting and hit testing.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct SplitLayout {
    pub first: Rect,
    /// One cell thick, or empty when the panes do not fit.
    pub divider: Rect,
    pub second: Rect,
}

/// Allocation-free state for one resizable divider. Keep it between frames.
/// Call [Self::layout] when drawing, offer events to [Self::handle], and draw
/// again after a change. Resizing a narrow layout preserves the preferred ratio.
///
/// ```
/// use tidal_kit::{Event, Key, NarrowPane, Rect, Split, SplitOptions};
/// let mut split = Split::default();
/// let options = SplitOptions {
///     min_first: 8, min_second: 12, initial_percent: 40,
///     narrow: NarrowPane::Second, ..Default::default()
/// };
/// let area = Rect::new(5, 2, 41, 10);
/// assert_eq!(split.layout(area, options)?.divider.x, 21);
/// let right = Event::Key { key: Key::Right, mods: Default::default() };
/// assert!(split.handle(right, true));
/// assert_eq!(split.layout(area, options)?.first.w, 17);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[repr(C)]
#[derive(Default, Clone)]
pub struct Split {
    position: u32,
    dragging: u32,
    reserved: [u32; 10],
}

impl Split {
    /// Preferred first-pane share in basis points. Zero uses the initial percentage.
    /// While dragging, this reads the tentative position.
    pub const fn position(&self) -> u32 {
        self.position
    }

    /// Restore a saved preference (1..=9999), or reset to automatic with zero.
    /// Larger values return [Error::InvalidSplit] and leave the state intact.
    /// Call [Self::layout] again before handling input.
    pub fn set_position(&mut self, position: u32) -> Result<()> {
        if position > 9999 {
            return Err(Error::InvalidSplit);
        }
        *self = Self {
            position,
            ..Self::default()
        };
        Ok(())
    }

    /// Whether a left-button drag is in progress.
    pub const fn dragging(&self) -> bool {
        self.dragging != 0
    }

    /// Lay out the panes and remember the divider for subsequent events.
    /// Changing the area or options during a drag rolls back the drag.
    /// The right and bottom edges may not exceed 8192. Empty areas are valid.
    /// An invalid area or option returns [Error::InvalidSplit] without
    /// changing the previous layout.
    pub fn layout(&mut self, area: Rect, options: SplitOptions) -> Result<SplitLayout> {
        check_abi()?;
        let mut out = [Rect::default(); 3];
        // SAFETY: repr(C) state, area and three contiguous output rectangles
        // are disjoint and live for this call. No pointers are retained.
        let ok = unsafe {
            ffi::tidal_split_layout(
                self,
                &area,
                options.axis as u32,
                options.min_first,
                options.min_second,
                options.initial_percent.into(),
                options.narrow as u32,
                out.as_mut_ptr(),
            )
        };
        if ok != 1 {
            return Err(Error::InvalidSplit);
        }
        let [first, divider, second] = out;
        Ok(SplitLayout {
            first,
            divider,
            second,
        })
    }

    /// True means the divider consumed this event. Redraw after consumption.
    /// With keyboard focus, arrows move one cell (Shift moves five), Home/End
    /// jump to either limit and Enter resets. Drag with the left button using
    /// absolute coordinates, middle-click to reset or press Escape to undo a drag.
    ///
    /// Before layout all events are ignored. Forward pointer events and
    /// Escape even without keyboard focus. Focus loss and paste begin
    /// also undo a drag but return false. In that case redraw
    /// and keep dispatching the event. Unknown or invalid events are ignored.
    pub fn handle(&mut self, event: Event, focused: bool) -> bool {
        let Some(words) = event.words() else {
            return false;
        };
        let words = words.map(u32::to_le);
        // SAFETY: the native function updates only this value and reads six
        // little-endian event words. It retains neither pointer.
        unsafe { ffi::tidal_split_event(self, words.as_ptr(), focused.into()) == 1 }
    }
}
