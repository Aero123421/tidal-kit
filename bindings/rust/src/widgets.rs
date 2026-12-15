//! Native layout and embeddable cell components.
use super::{
    check_abi, ffi, size, Axis, DesignState, DesignSystem, Error, Event, Rect, Result, Style,
    Tidal, Wrap,
};
use std::{ffi::c_void, marker::PhantomData, ptr::NonNull, rc::Rc};

/// Fixed cells take precedence over percentages of the gap-free extent.
/// Flexible tracks divide the remaining cells by weight.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Track {
    Fixed(u32),
    Percent(u8),
    Flex(u16),
}

impl From<Track> for ffi::Track {
    fn from(t: Track) -> Self {
        let (kind, value) = match t {
            Track::Fixed(n) => (0, n),
            Track::Percent(n) => (1, n.into()),
            Track::Flex(n) => (2, n.into()),
        };
        Self { kind, value }
    }
}

/// A row or column for [arrange]. The default is a required, flexible cell.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct TrackSpec {
    /// Minimum size in cells, up to 8192. Zero means one.
    pub min: u32,
    /// Maximum size in cells, up to 8192. Zero means unlimited.
    pub max: u32,
    /// Share of extra cells, up to 65535. Zero means one.
    pub weight: u32,
    /// Zero is required. Optional tracks use 1..=255, highest first.
    pub priority: u32,
}

impl TrackSpec {
    /// Set both bounds to the same size. Use 1..=8192 for a fixed track.
    /// Zero selects the flexible default.
    pub const fn fixed(cells: u32) -> Self {
        Self {
            min: cells,
            max: cells,
            weight: 0,
            priority: 0,
        }
    }
}

/// Absolute positions in original track order, independent of any screen.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Arrangement {
    /// One rectangle per input. Hidden tracks have a zero rectangle.
    pub rects: Vec<Rect>,
    /// False when nothing fits or any required minimum cannot fit.
    pub fits: bool,
    /// Number of visible tracks.
    pub shown: u32,
    /// Actual uniform gap between visible tracks.
    pub gap: u32,
    /// Unassigned cells at the trailing edge.
    pub spare: u32,
}

fn layout_rects(count: usize) -> Result<Vec<Rect>> {
    if !(1..=64).contains(&count) {
        return Err(Error::InvalidLayout);
    }
    check_abi()?;
    let mut rects = Vec::new();
    rects
        .try_reserve_exact(count)
        .map_err(|_| Error::Allocation)?;
    rects.resize(count, Rect::default());
    Ok(rects)
}

/// Fit 1..=64 columns or rows without a screen. Bounds endpoints and gap
/// must be at most 8192. After required minima, try optional tracks by
/// descending priority, skipping those that cannot fit. Earlier ties win.
/// Restore as much gap as fits, then share extra space by weight up to caps.
/// Insufficient space yields `fits == false` with all rectangles empty.
///
/// ```
/// use tidal_kit::{arrange, Axis, Rect, TrackSpec};
/// let panes = [
///     TrackSpec { priority: 1, ..TrackSpec::fixed(12) },
///     TrackSpec { min: 24, ..Default::default() },
/// ];
/// let plan = arrange(Rect::new(2, 1, 30, 8), Axis::Columns, 1, &panes)?;
/// assert!(plan.fits);
/// assert_eq!(plan.rects, [Rect::default(), Rect::new(2, 1, 30, 8)]);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn arrange(bounds: Rect, axis: Axis, gap: u32, tracks: &[TrackSpec]) -> Result<Arrangement> {
    let mut rects = layout_rects(tracks.len())?;
    let mut out = ffi::Arrangement::default();
    // SAFETY: both C-layout arrays have count entries. The output is exclusive
    // and native layout retains no pointers.
    let ok = unsafe {
        ffi::tidal_arrange(
            &bounds,
            axis as u32,
            gap,
            tracks.as_ptr(),
            tracks.len() as u32,
            rects.as_mut_ptr(),
            &mut out,
        )
    };
    if ok != 1 {
        return Err(Error::InvalidLayout);
    }
    Ok(Arrangement {
        rects,
        fits: out.fits != 0,
        shown: out.shown,
        gap: out.gap,
        spare: out.spare,
    })
}

#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Align {
    Left,
    Center,
    Right,
}

/// Preferred size in terminal cells for [flow]. A zero dimension hides the item.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct FlowItem {
    pub width: u32,
    pub height: u32,
}

impl FlowItem {
    pub const fn new(width: u32, height: u32) -> Self {
        Self { width, height }
    }
}

/// Visible layout of wrapped controls. Partially visible lines and items count.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Flow {
    /// Clipped absolute rectangles in input order, zero for hidden items.
    pub rects: Vec<Rect>,
    /// Occupied height including gaps between lines.
    pub height: u32,
    pub lines: u32,
    pub shown: u32,
    /// Actual gap between lines, zero for fewer than two visible lines.
    pub row_gap: u32,
}

impl Flow {
    /// Original item index at an absolute cell. Gaps return `None`.
    pub fn hit(&self, x: u32, y: u32) -> Option<usize> {
        self.rects
            .iter()
            .position(|r| x >= r.x && x - r.x < r.w && y >= r.y && y - r.y < r.h)
    }
}

/// Wrap 1..=64 measured controls without a screen. Bounds endpoints, sizes
/// and gaps must be at most 8192. Each line aligns independently and takes
/// its tallest item's height. Items align to the top. An overwide item
/// occupies a line alone. The vertical gap shrinks before clipping.
///
/// ```
/// use tidal_kit::{flow, measure, Align, FlowItem, Rect};
/// let button = |label: &str| measure(label).map(|w| FlowItem::new(w + 2, 1));
/// let items = [button("CSV")?, button("JSON")?];
/// let layout = flow(Rect::new(2, 3, 8, 2), 1, 0, Align::Left, &items)?;
/// assert_eq!(layout.hit(2, 4), Some(1));
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub fn flow(
    bounds: Rect,
    gap: u32,
    row_gap: u32,
    alignment: Align,
    items: &[FlowItem],
) -> Result<Flow> {
    let mut rects = layout_rects(items.len())?;
    let mut out = ffi::FlowResult::default();
    // SAFETY: both C-layout arrays have one entry per item. The output is
    // exclusive and the native call retains no pointers.
    let ok = unsafe {
        ffi::tidal_flow(
            &bounds,
            gap,
            row_gap,
            alignment as u32,
            items.as_ptr(),
            items.len() as u32,
            rects.as_mut_ptr(),
            &mut out,
        )
    };
    if ok != 1 {
        return Err(Error::InvalidLayout);
    }
    Ok(Flow {
        rects,
        height: out.height,
        lines: out.lines,
        shown: out.shown,
        row_gap: out.row_gap,
    })
}

/// Visual state of a button or checkbox. Input routing remains separate.
/// See [crate::FocusRouter::button_state] for captured presses.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum ButtonState {
    #[default]
    Normal = 0,
    Focused = 1,
    /// Adds an underline to the focus indicator, including in monochrome.
    Pressed = 2,
    /// Also disable the corresponding [crate::FocusRegion] to block input.
    Disabled = 3,
}

/// Widget palette in 0xRRGGBB, matching Zig's widgets.Theme.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Theme {
    pub bg: u32,
    pub fg: u32,
    pub muted: u32,
    pub edge: u32,
    pub accent: u32,
    pub selected: u32,
}
impl Theme {
    /// Build a palette once, preserving `bg` and adjusting `fg` and `accent`
    /// as needed in both RGB and xterm indexed output. Foreground, accent
    /// and muted text meet 4.5:1 on both background and selected rows.
    /// Accent against edge meets 3:1. With `high_contrast`, text must meet
    /// 7:1 and edge against background must also meet 3:1.
    ///
    /// Returns [Error::InvalidTheme] if a color exceeds 0xffffff or the
    /// requested contrast cannot be achieved with this background.
    ///
    /// ```
    /// use tidal_kit::{contrast_ratio, Mode, Theme};
    /// let theme = Theme::from_colors(0xffffff, 0x333333, 0xffc18f, true)?;
    /// assert_eq!(theme.bg, 0xffffff);
    /// for mode in [Mode::Rgb, Mode::Indexed] {
    ///     assert!(contrast_ratio(theme.accent, theme.selected, mode).unwrap() >= 7.0);
    /// }
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn from_colors(bg: u32, fg: u32, accent: u32, high_contrast: bool) -> Result<Self> {
        check_abi()?;
        let mut theme = Self::default();
        // SAFETY: the native function writes one repr(C) theme on success
        // and does not retain the borrowed output pointer.
        let ok = unsafe {
            ffi::tidal_theme_from_colors(bg, fg, accent, high_contrast.into(), &mut theme)
        };
        if ok == 1 {
            Ok(theme)
        } else {
            Err(Error::InvalidTheme)
        }
    }

    /// Match the Dusk diff pane and diverging bar charts.
    pub const DUSK: Self = Self {
        bg: 0x101321,
        fg: 0xe5e8f4,
        muted: 0x9da8ca,
        edge: 0x343e59,
        accent: 0xffc18f,
        selected: 0x252c45,
    };

    /// Bright text and cyan focus on black. See the SDK accessibility guide.
    pub const HIGH_CONTRAST_DARK: Self = Self {
        bg: 0x000000,
        fg: 0xffffff,
        muted: 0xbcd6ed,
        edge: 0x626e79,
        accent: 0x7cfff6,
        selected: 0x101528,
    };

    /// Dark text and blue focus on white.
    pub const HIGH_CONTRAST_LIGHT: Self = Self {
        bg: 0xffffff,
        fg: 0x081420,
        muted: 0x30184a,
        edge: 0x72798a,
        accent: 0x001756,
        selected: 0xe5f0ff,
    };
}

impl Default for Theme {
    fn default() -> Self {
        Self {
            bg: 0x0b0e18,
            fg: 0xf2f1fc,
            muted: 0x959fbc,
            edge: 0x303a55,
            accent: 0x69e1e5,
            selected: 0x24223d,
        }
    }
}

pub(super) fn drawn(ok: u32) -> Result<()> {
    if ok == 1 {
        Ok(())
    } else {
        Err(Error::Render)
    }
}

impl Tidal {
    /// The full terminal surface. Recompute it after a resize.
    pub fn area(&self) -> Rect {
        Rect::new(0, 0, self.width, self.height)
    }

    fn split<const N: usize>(
        &self,
        area: Rect,
        axis: Axis,
        gap: u32,
        tracks: [Track; N],
    ) -> Result<[Rect; N]> {
        if !(1..=64).contains(&N) {
            return Err(Error::InvalidLayout);
        }
        let raw = tracks.map(ffi::Track::from);
        let mut out = [Rect::default(); N];
        // SAFETY: The live grid is read only. Both native arrays have N elements,
        // are disjoint, and the layout function does not retain any pointers.
        if unsafe {
            ffi::tidal_layout_split(
                self.ctx.as_ptr(),
                &area,
                axis as u32,
                gap,
                raw.as_ptr(),
                N as u32,
                out.as_mut_ptr(),
            )
        } == 1
        {
            Ok(out)
        } else {
            Err(Error::InvalidLayout)
        }
    }

    /// Top to bottom, clipping the parent to the current surface.
    pub fn rows<const N: usize>(
        &self,
        area: Rect,
        gap: u32,
        tracks: [Track; N],
    ) -> Result<[Rect; N]> {
        self.split(area, Axis::Rows, gap, tracks)
    }

    /// Left to right, with 1..64 tracks and a gap in cells.
    ///
    /// ```
    /// use tidal_kit::{Tidal, Track::*};
    /// let screen = Tidal::new(80, 16)?;
    /// let [nav, main] = screen.columns(screen.area(), 1, [Fixed(24), Flex(1)])?;
    /// assert_eq!((nav.w, main.x, main.w), (24, 25, 55));
    /// # Ok::<(),tidal_kit::Error>(())
    /// ```
    pub fn columns<const N: usize>(
        &self,
        area: Rect,
        gap: u32,
        tracks: [Track; N],
    ) -> Result<[Rect; N]> {
        self.split(area, Axis::Columns, gap, tracks)
    }

    /// One line, ellipsized at a glyph boundary.
    pub fn label(&mut self, area: Rect, text: &str, align: Align, theme: Theme) -> Result<()> {
        let n = size(text)?;
        // SAFETY: live exclusive grid, bounded text and native-layout values valid for this call.
        drawn(unsafe {
            ffi::tidal_label(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                n,
                align as u32,
                &theme,
            )
        })
    }

    /// Like [Self::label] with explicit colors and attributes.
    pub fn label_style(
        &mut self,
        area: Rect,
        text: &str,
        align: Align,
        style: Style,
    ) -> Result<()> {
        let n = size(text)?;
        // SAFETY: bounded UTF-8 and the rectangle are borrowed only for this draw.
        drawn(unsafe {
            ffi::tidal_label_style(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                n,
                align as u32,
                style.fg,
                style.bg,
                style.attrs.0,
            )
        })
    }

    /// Paint a button. The host controls activation and focus.
    pub fn button(&mut self, area: Rect, text: &str, focused: bool, theme: Theme) -> Result<()> {
        let n = size(text)?;
        // SAFETY: no argument pointing into Rust memory is kept after the call.
        drawn(unsafe {
            ffi::tidal_button(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                n,
                focused.into(),
                &theme,
            )
        })
    }

    /// Paint a button with explicit focus, press or disabled feedback.
    /// See [crate::FocusRouter::confirmed] for activation on release.
    pub fn button_state(
        &mut self,
        area: Rect,
        text: &str,
        state: ButtonState,
        theme: Theme,
    ) -> Result<()> {
        let n = size(text)?;
        // SAFETY: the native draw borrows the text, rectangle and theme only for this call.
        drawn(unsafe {
            ffi::tidal_button_ex(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                n,
                state as u32,
                &theme,
            )
        })
    }

    /// Paint one checkbox row. Keep `checked` in your model and toggle it
    /// when [crate::FocusRouter::confirmed] reports the checkbox ID.
    ///
    /// ```
    /// use tidal_kit::{Event, FocusRegion, FocusRouter, Key, Theme, Tidal};
    /// let mut ui = Tidal::new(18, 1)?;
    /// let mut focus = FocusRouter::new(1)?;
    /// let row = ui.area();
    /// focus.sync(&ui, &[FocusRegion::new(1, row).capture()], false)?;
    /// let mut checked = false;
    /// let space = Event::Key { key: Key::Character(' '), mods: Default::default() };
    /// if focus.route(space).is_some() && focus.confirmed() == Some(1) {
    ///     checked = !checked;
    /// }
    /// ui.checkbox(row, "Notify", checked, focus.button_state(1), Theme::default())?;
    /// assert!(ui.snapshot()?.starts_with("[x] Notify"));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn checkbox(
        &mut self,
        area: Rect,
        text: &str,
        checked: bool,
        state: ButtonState,
        theme: Theme,
    ) -> Result<()> {
        let n = size(text)?;
        // SAFETY: the native draw borrows the text, rectangle and theme only for this call.
        drawn(unsafe {
            ffi::tidal_checkbox(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                n,
                checked.into(),
                state as u32,
                &theme,
            )
        })
    }

    /// Paint a frame and return the absolute rectangle inside its borders.
    pub fn titled_panel(&mut self, area: Rect, title: &str, theme: Theme) -> Result<Rect> {
        let n = size(title)?;
        let mut inside = Rect::default();
        // SAFETY: output is separate from the input rectangle and bounded text.
        drawn(unsafe {
            ffi::tidal_panel_title(
                self.ctx.as_ptr(),
                &area,
                title.as_ptr(),
                n,
                &theme,
                &mut inside,
            )
        })?;
        Ok(inside)
    }

    /// Draw wrapped plain text. Returns visible rows consumed.
    pub fn paragraph(&mut self, area: Rect, text: &str, theme: Theme) -> Result<u32> {
        let n = size(text)?;
        // SAFETY: the grid is exclusive and the text length was checked.
        let rows =
            unsafe { ffi::tidal_paragraph(self.ctx.as_ptr(), &area, text.as_ptr(), n, &theme) };
        if rows == u32::MAX {
            Err(Error::Render)
        } else {
            Ok(rows)
        }
    }

    /// Clear the rectangle and render Markdown from a wrapped row offset.
    /// Reflows the document each call. Returns the number of visible rows.
    pub fn markdown(
        &mut self,
        area: Rect,
        text: &str,
        first_row: u32,
        theme: Theme,
    ) -> Result<u32> {
        let n = size(text)?;
        // SAFETY: the grid is exclusive and no Rust borrow outlives this call.
        let rows = unsafe {
            ffi::tidal_markdown(
                self.ctx.as_ptr(),
                &area,
                text.as_ptr(),
                n,
                first_row,
                &theme,
            )
        };
        if rows == u32::MAX {
            Err(Error::Render)
        } else {
            Ok(rows)
        }
    }
}

pub(crate) fn pack_labels(labels: &[impl AsRef<str>], max_bytes: usize) -> Result<Vec<u8>> {
    let mut data = Vec::new();
    for label in labels {
        let bytes = label.as_ref().as_bytes();
        if bytes.len() >= max_bytes - data.len() || bytes.contains(&0) {
            return Err(Error::InvalidLabels);
        }
        data.try_reserve(bytes.len() + 1)
            .map_err(|_| Error::Allocation)?;
        data.extend_from_slice(bytes);
        data.push(0);
    }
    Ok(data)
}

// The ABI reserves one result per original index after TIDAL_PICK_CHOSEN.
const PICKER_LIMIT: usize = 131_072;
const PICK_CHOSEN: u32 = 4;
const PICK_CONFIRMED: u32 = PICK_CHOSEN + PICKER_LIMIT as u32;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PickResult {
    Ignored,
    Changed,
    Cancelled,
    /// For example, a paste exceeding 1,024 UTF-8 bytes.
    Rejected,
    /// Zero-based position in the original, unfiltered labels.
    Chosen(usize),
}

/// What plain Enter would do in an embedded picker right now.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[non_exhaustive]
pub enum PickConfirmation {
    /// Accept the highlighted row, checking it in a checklist.
    Current,
    /// Accept all checks, including filtered-out rows.
    Checked,
    /// Wait for the paste to finish.
    PendingPaste,
    /// Input was rejected. Edit, move or reset.
    Rejected,
    /// Give the picker more space.
    TooSmall,
    /// Redraw the changed preview or result list.
    Stale,
    /// No matching row or checked set.
    NoMatches,
    /// The highlighted label cannot fit.
    Unreadable,
    /// Invalid or unknown native status.
    Invalid,
}

impl PickConfirmation {
    /// Whether this result permits confirmation.
    pub fn can_confirm(self) -> bool {
        matches!(self, Self::Current | Self::Checked)
    }
}

/// A searchable list that lives inside a larger screen. Has no terminal I/O.
///
/// ```
/// use tidal_kit::{Picker, Tidal, Event, Key, Theme};
/// let mut items = Picker::new(&["Build", "日本語ガイド"])?;
/// let mut ui = Tidal::new(30, 4)?;
/// items.handle(Event::Key {key: Key::Character('日'), mods: Default::default()});
/// items.draw(&mut ui, tidal_kit::Rect::new(1, 0, 28, 4), true, Theme::default())?;
/// assert_eq!(items.selected(), Some(1));
/// assert!(ui.snapshot()?.contains("日本語ガイド"));
/// # Ok::<(),tidal_kit::Error>(())
/// ```
pub struct Picker {
    handle: NonNull<c_void>,
    _owner: PhantomData<Rc<()>>,
}
impl Drop for Picker {
    fn drop(&mut self) {
        // SAFETY: a picker exclusively owns one native allocation.
        unsafe { ffi::tidal_picker_destroy(self.handle.as_ptr()) }
    }
}
impl Picker {
    /// Copy up to 131,072 UTF-8 labels. The packed buffer may be up to 16 MiB
    /// including one NUL separator per label. Empty lists are valid.
    pub fn new(labels: &[impl AsRef<str>]) -> Result<Self> {
        Self::create(labels, false)
    }

    fn create(labels: &[impl AsRef<str>], multi: bool) -> Result<Self> {
        check_abi()?;
        if labels.len() > PICKER_LIMIT {
            return Err(Error::InvalidLabels);
        }
        let data = pack_labels(labels, 16 << 20)?;
        let create = if multi {
            ffi::tidal_picker_create_multi
        } else {
            ffi::tidal_picker_create
        };
        // SAFETY: bounded bytes are copied into the new picker before return.
        let handle = NonNull::new(unsafe { create(data.as_ptr(), data.len() as u32) })
            .ok_or(Error::Allocation)?;
        Ok(Self {
            handle,
            _owner: PhantomData,
        })
    }

    fn send(&mut self, event: Event) -> u32 {
        let Some(words) = event.words() else {
            return 0;
        };
        let raw = words.map(u32::to_le);
        // SAFETY: six aligned event words, no retained borrow.
        unsafe { ffi::tidal_picker_event(self.handle.as_ptr(), raw.as_ptr()) }
    }

    /// Forward input including all paste events. Mouse coordinates are absolute.
    pub fn handle(&mut self, event: Event) -> PickResult {
        match self.send(event) {
            0 => PickResult::Ignored,
            1 => PickResult::Changed,
            2 => PickResult::Cancelled,
            n if (PICK_CHOSEN..PICK_CONFIRMED).contains(&n) => {
                PickResult::Chosen((n - PICK_CHOSEN) as usize)
            }
            _ => PickResult::Rejected,
        }
    }

    /// Record the current hit area, clear it and draw only the visible rows.
    pub fn draw(&mut self, ui: &mut Tidal, area: Rect, focused: bool, theme: Theme) -> Result<()> {
        // SAFETY: both native handles are live, distinct and exclusively borrowed.
        drawn(unsafe {
            ffi::tidal_picker_draw(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                &area,
                focused.into(),
                &theme,
            )
        })
    }

    /// Paint with a scoped system and update the absolute mouse hit area.
    /// Only [DesignState::FOCUSED] and [DesignState::DISABLED] are accepted.
    /// Disabled overrides focus and affects painting only. The host must
    /// stop forwarding input to disabled pickers. Both area ends must be
    /// at most 8192 before clipping.
    pub fn draw_styled(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        state: DesignState,
        system: &DesignSystem<'_>,
    ) -> Result<()> {
        system.with_system(|raw| {
            // SAFETY: both native handles are exclusively borrowed and the
            // system and patches stay live for this synchronous draw.
            drawn(unsafe {
                ffi::tidal_picker_draw_styled(
                    self.handle.as_ptr(),
                    ui.ctx.as_ptr(),
                    &area,
                    raw,
                    state.bits(),
                )
            })
        })
    }

    /// Check plain Enter without sending a key or consuming a pending paste.
    /// The host still controls focus, disabled state and validation. Use
    /// [Self::handle] to process the actual key and commit its result.
    pub fn confirmation(&self) -> PickConfirmation {
        // SAFETY: the query only reads the live picker.
        match unsafe { ffi::tidal_picker_confirmation(self.handle.as_ptr()) } {
            1 => PickConfirmation::Current,
            2 => PickConfirmation::Checked,
            3 => PickConfirmation::PendingPaste,
            4 => PickConfirmation::Rejected,
            5 => PickConfirmation::TooSmall,
            6 => PickConfirmation::Stale,
            7 => PickConfirmation::NoMatches,
            8 => PickConfirmation::Unreadable,
            _ => PickConfirmation::Invalid,
        }
    }

    /// Whether plain Enter would accept the preview. See [Self::confirmation].
    pub fn can_confirm(&self) -> bool {
        self.confirmation().can_confirm()
    }

    /// Preview index in the original labels, or None if no entry matches.
    /// Use [Self::confirmation] to check what Enter would do.
    pub fn selected(&self) -> Option<usize> {
        // SAFETY: this reads a live picker; zero is the native no-selection sentinel.
        let index = unsafe { ffi::tidal_picker_selected(self.handle.as_ptr()) };
        index.checked_sub(1).map(|n| n as usize)
    }

    /// Number of labels matching the current query.
    pub fn count(&self) -> usize {
        // SAFETY: read-only query on a live picker.
        unsafe { ffi::tidal_picker_count(self.handle.as_ptr()) as usize }
    }

    /// Current UTF-8 filter, excluding a paste that is still in progress.
    pub fn query(&self) -> String {
        let mut data = [0u8; 1024];
        // SAFETY: the native picker returns at most 1024 bytes and does not retain the buffer.
        let n = unsafe {
            ffi::tidal_picker_query(self.handle.as_ptr(), data.as_mut_ptr(), data.len() as u32)
        };
        String::from_utf8_lossy(&data[..n as usize]).into_owned()
    }

    /// Clear the search and return to the first item.
    pub fn reset(&mut self) {
        // SAFETY: exclusive access to the picker.
        unsafe { ffi::tidal_picker_reset(self.handle.as_ptr()) }
    }
}

/// Outcome of [MultiPicker::handle].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum MultiPickResult {
    Ignored,
    Changed,
    Cancelled,
    /// Redraw to show the rejected input. No rows have been confirmed.
    Rejected,
    /// Read [MultiPicker::checked] for the confirmed original indices.
    Confirmed,
}

/// A searchable checklist with no terminal I/O. For a standalone prompt see
/// [crate::pick_many]. Tab toggles the highlighted row and advances. Shift+Tab
/// toggles and moves back. Ctrl+T toggles all matches, keeping hidden checks.
/// F2 or a left click toggles in place. Shift+Up/Down or Shift+click extends
/// the range. Space filters, and Enter confirms the checked rows
/// or checks the highlighted row if none are checked.
///
/// ```
/// use tidal_kit::{Event, Key, MultiPicker, MultiPickResult};
/// let mut files = MultiPicker::new(&["src", "tests", "docs"])?;
/// files.set_checked(2, true)?;
/// let key = |key| Event::Key { key, mods: Default::default() };
/// files.handle(key(Key::Character('t'))); // Only "tests" matches.
/// files.handle(key(Key::Tab));
/// assert_eq!(files.handle(key(Key::Enter)), MultiPickResult::Confirmed);
/// assert_eq!(files.checked()?, [1, 2]); // "docs" is still checked.
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct MultiPicker {
    picker: Picker,
    len: usize,
}

impl MultiPicker {
    /// Copy labels under the same limits as [Picker::new]. Starts unchecked.
    pub fn new(labels: &[impl AsRef<str>]) -> Result<Self> {
        Ok(Self {
            picker: Picker::create(labels, true)?,
            len: labels.len(),
        })
    }

    /// Forward input including all paste events. Mouse coordinates are absolute.
    pub fn handle(&mut self, event: Event) -> MultiPickResult {
        match self.picker.send(event) {
            0 => MultiPickResult::Ignored,
            1 => MultiPickResult::Changed,
            2 => MultiPickResult::Cancelled,
            PICK_CONFIRMED => MultiPickResult::Confirmed,
            _ => MultiPickResult::Rejected,
        }
    }

    /// Clear the area, draw visible rows and update the mouse hit area.
    pub fn draw(&mut self, ui: &mut Tidal, area: Rect, focused: bool, theme: Theme) -> Result<()> {
        self.picker.draw(ui, area, focused, theme)
    }

    /// Paint the checklist and its status with the same options as
    /// [Picker::draw_styled]. Disabled changes appearance only.
    pub fn draw_styled(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        state: DesignState,
        system: &DesignSystem<'_>,
    ) -> Result<()> {
        self.picker.draw_styled(ui, area, state, system)
    }

    /// Check plain Enter without changing checks or consuming a pending paste.
    /// [PickConfirmation::Checked] includes hidden checks even with no matches.
    /// The app still controls focus, disabled state and validation.
    pub fn confirmation(&self) -> PickConfirmation {
        self.picker.confirmation()
    }

    /// Whether plain Enter would accept the checked set or highlighted row.
    pub fn can_confirm(&self) -> bool {
        self.confirmation().can_confirm()
    }

    /// Original index of the highlighted row, independent of its check mark.
    pub fn selected(&self) -> Option<usize> {
        self.picker.selected()
    }

    /// Number of search matches, or the number of rows when review opened.
    /// In review, unchecking a row leaves it in place for undo.
    pub fn count(&self) -> usize {
        self.picker.count()
    }

    /// Current UTF-8 filter, excluding a paste in progress.
    pub fn query(&self) -> String {
        self.picker.query()
    }

    /// Clear the filter and all checks and return to the first row.
    pub fn reset(&mut self) {
        self.picker.reset();
    }

    /// Check state at an original index, even when hidden by the filter.
    pub fn is_checked(&self, index: usize) -> Result<bool> {
        let index = u32::try_from(index).map_err(|_| Error::InvalidLabels)?;
        // SAFETY: read-only query on a live multi-picker. Native code checks the index.
        match unsafe { ffi::tidal_picker_is_checked(self.picker.handle.as_ptr(), index) } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Error::InvalidLabels),
        }
    }

    /// Let F3 review checked rows in input order, including hidden matches.
    /// Off by default so the host can use F3. F2 removes or restores a check.
    /// Esc, F3 or disabling review returns to search with the edits intact.
    /// Redraw after switching views. Until then Enter and clicks are ignored.
    pub fn set_review_enabled(&mut self, enabled: bool) -> Result<()> {
        // SAFETY: exclusive access to a live multi-picker and a boolean flag.
        if unsafe {
            ffi::tidal_picker_set_review_enabled(self.picker.handle.as_ptr(), enabled.into())
        } == 1
        {
            Ok(())
        } else {
            Err(Error::WrongAbi)
        }
    }

    /// Whether the checked rows are open. Route Esc here before closing the host.
    pub fn reviewing(&self) -> bool {
        // SAFETY: read-only query on a live multi-picker.
        unsafe { ffi::tidal_picker_reviewing(self.picker.handle.as_ptr()) == 1 }
    }

    /// Set a check by original index. A change returns to search.
    /// Repeating the same setting leaves the view unchanged.
    pub fn set_checked(&mut self, index: usize, checked: bool) -> Result<()> {
        let index = u32::try_from(index).map_err(|_| Error::InvalidLabels)?;
        // SAFETY: exclusive access to the picker. Native code checks the index.
        if unsafe {
            ffi::tidal_picker_set_checked(self.picker.handle.as_ptr(), index, checked.into())
        } == 1
        {
            Ok(())
        } else {
            Err(Error::InvalidLabels)
        }
    }

    /// All checked original indices in ascending order, including hidden rows.
    pub fn checked(&self) -> Result<Vec<usize>> {
        let n = self.checked_into(&mut [])?;
        read_indices(n, self.len, Error::InvalidLabels, |out| {
            self.copy_checks(out)
        })
    }

    /// Return the total checked count. Copy indices in source order only if
    /// the whole result fits, otherwise leave `out` untouched. Pass an empty
    /// slice to count checks without allocating.
    pub fn checked_into(&self, out: &mut [u32]) -> Result<usize> {
        let n = self.copy_checks(out) as usize;
        if n > self.len {
            return Err(Error::InvalidLabels);
        }
        Ok(n)
    }

    fn copy_checks(&self, out: &mut [u32]) -> u32 {
        let capacity = out.len().min(self.len) as u32;
        // SAFETY: the output has room for capacity words and is never retained.
        unsafe {
            ffi::tidal_picker_checked(self.picker.handle.as_ptr(), out.as_mut_ptr(), capacity)
        }
    }
}

// Read ABI words into a bounded buffer, then expose indices usable directly
// with the caller's original slice. Repeated queries can use checked_into.
pub(crate) fn read_indices(
    capacity: usize,
    labels: usize,
    invalid: Error,
    read: impl FnOnce(&mut [u32]) -> u32,
) -> Result<Vec<usize>> {
    let mut words = Vec::new();
    words
        .try_reserve_exact(capacity)
        .map_err(|_| Error::Allocation)?;
    words.resize(capacity, 0);
    let n = read(&mut words) as usize;
    let rows = words.get(..n).ok_or(invalid)?;
    let mut indices = Vec::new();
    indices
        .try_reserve_exact(n)
        .map_err(|_| Error::Allocation)?;
    for &word in rows {
        let index = word as usize;
        if index >= labels || indices.last().is_some_and(|&prev| prev >= index) {
            return Err(invalid);
        }
        indices.push(index);
    }
    Ok(indices)
}

// The field and multiline editor report the required UTF-8 length before
// copying. A read-only borrow keeps both calls on the same document.
pub(crate) fn copy_editor_text(
    limit: usize,
    invalid: Error,
    read: impl Fn(&mut [u8]) -> u32,
) -> Result<String> {
    let n = read(&mut []) as usize;
    copy_sized_text(n, limit, invalid, read)
}

fn copy_sized_text(
    n: usize,
    limit: usize,
    invalid: Error,
    read: impl Fn(&mut [u8]) -> u32,
) -> Result<String> {
    if n > limit {
        return Err(invalid);
    }
    let mut bytes = Vec::new();
    bytes.try_reserve_exact(n).map_err(|_| Error::Allocation)?;
    bytes.resize(n, 0);
    if read(&mut bytes) as usize != n {
        return Err(invalid);
    }
    String::from_utf8(bytes).map_err(|_| invalid)
}

/// Outcome of routing one event to a [TextArea].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum EditResult {
    Ignored,
    Moved,
    Edited,
    /// Invalid or oversized input. The document is unchanged.
    Rejected,
}

impl EditResult {
    fn decode(value: u32) -> Result<Self> {
        match value {
            0 => Ok(Self::Ignored),
            1 => Ok(Self::Moved),
            2 => Ok(Self::Edited),
            3 => Ok(Self::Rejected),
            _ => Err(Error::TextArea),
        }
    }
}

/// Whether a [TextArea] can submit its current document.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SubmissionState {
    /// The native library returned an unknown state.
    Invalid,
    /// The draft can be submitted, even if empty.
    Ready,
    /// Wait for the paste to finish.
    PendingPaste,
    /// Correct the input or explicitly keep the existing draft.
    Rejected,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TextAreaState {
    /// Zero-based logical line.
    pub row: u32,
    /// Zero-based cell column in the logical line, even with soft wrapping.
    pub column: u32,
    /// Logical lines. Use [TextArea::height_for_width] for visual rows.
    pub line_count: u32,
    /// Half-open UTF-8 byte range. Empty at the cursor when nothing is selected.
    pub selection: std::ops::Range<usize>,
}

/// [TextArea::find] defaults to an exact forward search with one wrap.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct SearchOptions {
    /// Search before the selection and put the caret at the start of the hit.
    pub backward: bool,
    /// Use Unicode simple case folding, without normalization.
    pub ignore_case: bool,
    /// Stop at the edge of the document.
    pub no_wrap: bool,
}

/// An owned multiline editor. The host chooses when to submit or cancel.
///
/// ```
/// use tidal_kit::TextArea;
/// let mut draft = TextArea::new("Title\n", 128)?;
/// draft.insert("日本")?;
/// assert_eq!(draft.state()?.column, 4);
/// assert_eq!(draft.text()?, "Title\n日本");
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct TextArea {
    handle: NonNull<c_void>,
    _owner: PhantomData<Rc<()>>,
}

impl Drop for TextArea {
    fn drop(&mut self) {
        // SAFETY: this handle is uniquely owned and destroyed exactly once.
        unsafe { ffi::tidal_textarea_destroy(self.handle.as_ptr()) }
    }
}

impl TextArea {
    const WRAP_NONE: u32 = 2;

    /// Copy plain text (tabs, LF and CRLF allowed), starting at its end.
    /// The document limit must be between 1 byte and 1 MiB inclusive.
    pub fn new(text: &str, max_bytes: usize) -> Result<Self> {
        check_abi()?;
        if !(1..=super::MAX_TEXT_BYTES).contains(&max_bytes) || text.len() > max_bytes {
            return Err(Error::TextArea);
        }
        // SAFETY: both lengths fit u32 and the editor copies the input.
        let handle = NonNull::new(unsafe {
            ffi::tidal_textarea_create(text.as_ptr(), text.len() as u32, max_bytes as u32)
        })
        .ok_or(Error::TextArea)?;
        Ok(Self {
            handle,
            _owner: PhantomData,
        })
    }

    /// Start a clean document, reset history, invalidate old revision tokens
    /// and move to the end. Failure leaves the current document intact.
    pub fn set(&mut self, text: &str) -> Result<()> {
        let len = size(text)?;
        // SAFETY: exclusive handle and a bounded string valid for the call.
        match unsafe { ffi::tidal_textarea_set(self.handle.as_ptr(), text.as_ptr(), len) } {
            1 => Ok(()),
            _ => Err(Error::TextArea),
        }
    }

    /// Set soft wrapping. `None` restores horizontal scrolling (the default).
    /// [Wrap::Word] prefers breaks after ASCII spaces and tabs. [Wrap::Glyph]
    /// breaks at grapheme boundaries. [Wrap::Prose] also considers East Asian
    /// punctuation. All modes preserve source bytes and edit history.
    /// The mode survives [Self::set]. Redraw after a change before mouse input.
    pub fn set_wrap(&mut self, wrap: Option<Wrap>) -> Result<()> {
        let mode = wrap.map_or(Self::WRAP_NONE, |w| w as u32);
        // SAFETY: a live, exclusive editor and a supported native mode.
        match unsafe { ffi::tidal_textarea_set_wrap(self.handle.as_ptr(), mode) } {
            1 => Ok(()),
            0 => Err(Error::Allocation),
            _ => Err(Error::WrongAbi),
        }
    }

    /// Current soft wrap mode, or `None` for horizontal scrolling.
    pub fn wrap(&self) -> Result<Option<Wrap>> {
        // SAFETY: the live editor is borrowed only for this read.
        match unsafe { ffi::tidal_textarea_wrap(self.handle.as_ptr()) } {
            0 => Ok(Some(Wrap::Word)),
            1 => Ok(Some(Wrap::Glyph)),
            Self::WRAP_NONE => Ok(None),
            3 => Ok(Some(Wrap::Prose)),
            _ => Err(Error::WrongAbi),
        }
    }

    /// Count visual rows at a width of 0..=8192 cells without moving the viewport.
    /// Include space for the caret. Zero width or a zero cap gives zero rows.
    /// Pass `None` for all rows, or `Some(n)` to stop at n rows.
    ///
    /// ```
    /// use tidal_kit::{TextArea, Wrap};
    /// let mut draft = TextArea::new("abcdef", 64)?;
    /// draft.set_wrap(Some(Wrap::Word))?;
    /// assert_eq!(draft.height_for_width(3, None)?, 3); // abc, def, caret
    /// assert_eq!(draft.state()?.line_count, 1);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn height_for_width(&mut self, width: u32, max_rows: Option<u32>) -> Result<u32> {
        if width > 8192 {
            return Err(Error::InvalidWrapWidth);
        }
        // SAFETY: measurement may update the exclusively borrowed editor's index.
        match unsafe {
            ffi::tidal_textarea_height(self.handle.as_ptr(), width, max_rows.unwrap_or(u32::MAX))
        } {
            u32::MAX => Err(Error::WrongAbi),
            rows => Ok(rows),
        }
    }

    /// Current document token, local to this editor. Undo and redo restore
    /// prior tokens. Read alongside [Self::text] before starting a save.
    pub fn revision(&self) -> Result<u64> {
        // SAFETY: the live editor is borrowed only for this read.
        match unsafe { ffi::tidal_textarea_revision(self.handle.as_ptr()) } {
            0 => Err(Error::TextArea),
            revision => Ok(revision),
        }
    }

    /// Does the current revision differ from the last saved revision?
    /// No text comparison or copy is needed.
    pub fn modified(&self) -> Result<bool> {
        // SAFETY: the live editor is borrowed only for this read.
        match unsafe { ffi::tidal_textarea_modified(self.handle.as_ptr()) } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Error::TextArea),
        }
    }

    /// Record a successful write of this editor's snapshot. Serialize writes
    /// and pass the token captured with the saved text, even if more edits
    /// arrived meanwhile. [Self::set] invalidates all earlier tokens.
    ///
    /// ```
    /// use tidal_kit::TextArea;
    /// let mut draft = TextArea::new("title", 64)?;
    /// draft.insert("!")?;
    /// let (version, text) = (draft.revision()?, draft.text()?);
    /// draft.insert("…")?; // While the writer is saving "title!"
    /// assert_eq!(text, "title!");
    /// draft.mark_saved(version)?; // Only after success
    /// assert!(draft.modified()?);
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn mark_saved(&mut self, revision: u64) -> Result<()> {
        // SAFETY: the exclusive editor validates the scalar token.
        match unsafe { ffi::tidal_textarea_mark_saved(self.handle.as_ptr(), revision) } {
            1 => Ok(()),
            _ => Err(Error::TextArea),
        }
    }

    /// Select the next literal match after the selection, expanding to whole
    /// [graphemes](crate::graphemes). A hit cancels any pending paste or drag.
    /// A miss or empty query returns false without changes. Queries over
    /// 512 UTF-8 bytes return [Error::TextArea] without changes.
    pub fn find(&mut self, query: &str, options: SearchOptions) -> Result<bool> {
        if query.len() > 512 {
            return Err(Error::TextArea);
        }
        let flags = u32::from(options.backward)
            | (u32::from(options.ignore_case) << 1)
            | (u32::from(options.no_wrap) << 2);
        // SAFETY: the bounded query lives through this call. No pointer is retained.
        match unsafe {
            ffi::tidal_textarea_find(
                self.handle.as_ptr(),
                query.as_ptr(),
                query.len() as u32,
                flags,
            )
        } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Error::TextArea),
        }
    }

    /// Replace the selection or insert at the cursor. Empty input has no effect.
    pub fn insert(&mut self, text: &str) -> Result<()> {
        let len = size(text)?;
        // SAFETY: exclusive handle and a bounded string valid for the call.
        match unsafe { ffi::tidal_textarea_insert(self.handle.as_ptr(), text.as_ptr(), len) } {
            1 => Ok(()),
            _ => Err(Error::TextArea),
        }
    }

    /// Discard an unfinished paste when routing moves elsewhere. This keeps
    /// the text, selection, undo history and revision intact but blocks
    /// [Self::submission] until recovery.
    pub fn cancel_paste(&mut self) {
        // SAFETY: exclusive access to a live editor.
        unsafe { ffi::tidal_textarea_cancel_paste(self.handle.as_ptr()) }
    }

    /// Paste clipboard bytes as a single undoable edit, replacing any selection.
    /// Bare CR becomes LF. CRLF pairs are preserved. Pass `truncated = true`
    /// if the clipboard read stopped early, even if the prefix is valid UTF-8.
    /// Truncated, invalid or oversized pastes return [EditResult::Rejected]
    /// without changing the text or selection. An empty, complete paste is ignored.
    /// This cancels any pending paste stream or drag. For terminal paste events,
    /// forward the full sequence to [Self::handle] instead.
    ///
    /// ```
    /// use tidal_kit::{EditResult, TextArea};
    /// let mut draft = TextArea::new("", 64)?;
    /// assert_eq!(draft.paste(b"a\rb\r\n", false)?, EditResult::Edited);
    /// assert_eq!(draft.paste(b"partial", true)?, EditResult::Rejected);
    /// assert_eq!(draft.text()?, "a\nb\r\n");
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn paste(&mut self, text: impl AsRef<[u8]>, truncated: bool) -> Result<EditResult> {
        let bytes = text.as_ref();
        // One byte beyond the largest document forces native rejection, even
        // when the caller's byte count would overflow u32.
        let len = bytes.len().min(super::MAX_TEXT_BYTES + 1) as u32;
        // SAFETY: the editor is exclusively borrowed. The native call reads
        // at most the borrowed slice length and retains no pointer.
        EditResult::decode(unsafe {
            ffi::tidal_textarea_paste(self.handle.as_ptr(), bytes.as_ptr(), len, truncated.into())
        })
    }

    /// Select a half-open UTF-8 byte range in either direction. The second
    /// offset is the caret. Ranges expand to whole [graphemes](crate::graphemes), including CRLF.
    /// Equal offsets place the caret at the left boundary. Offsets past the
    /// end or inside a UTF-8 scalar return [Error::TextArea] without changes.
    /// A successful call ends any drag or unfinished paste.
    ///
    /// ```
    /// use tidal_kit::{find, TextArea};
    /// let mut draft = TextArea::new("Temperature: 20 K", 64)?;
    /// if let Some(hit) = find(draft.text()?, "k")? {
    ///     draft.select_bytes(hit.start, hit.end)?;
    ///     assert_eq!(draft.selected_text()?, "K");
    ///     draft.insert("K")?;
    /// }
    /// assert_eq!(draft.text()?, "Temperature: 20 K");
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn select_bytes(&mut self, anchor: usize, cursor: usize) -> Result<()> {
        let anchor = u32::try_from(anchor).map_err(|_| Error::TextArea)?;
        let cursor = u32::try_from(cursor).map_err(|_| Error::TextArea)?;
        // SAFETY: exclusive editor and checked offsets validated against the native text.
        match unsafe { ffi::tidal_textarea_select(self.handle.as_ptr(), anchor, cursor) } {
            1 => Ok(()),
            _ => Err(Error::TextArea),
        }
    }

    /// Move to a zero-based logical row and terminal cell column, clamped
    /// to the document. Inside a tab or grapheme the caret stops at its
    /// left edge. Set `extend` to keep the anchor. Ends a drag or pending paste.
    pub fn move_to(&mut self, row: usize, column: usize, extend: bool) -> Result<()> {
        let row = u32::try_from(row).unwrap_or(u32::MAX);
        let column = u32::try_from(column).unwrap_or(u32::MAX);
        // SAFETY: live exclusive handle. The editor clamps both scalar coordinates.
        match unsafe {
            ffi::tidal_textarea_move_to(self.handle.as_ptr(), row, column, extend.into())
        } {
            1 => Ok(()),
            _ => Err(Error::TextArea),
        }
    }

    fn read(&self, buffer: &mut [u8], selected: bool) -> u32 {
        let copy = if selected {
            ffi::tidal_textarea_selected
        } else {
            ffi::tidal_textarea_text
        };
        let capacity = buffer.len().min(super::MAX_TEXT_BYTES) as u32;
        // SAFETY: both readers borrow a live editor and copy only if
        // the complete value fits in the caller's writable storage.
        unsafe { copy(self.handle.as_ptr(), buffer.as_mut_ptr(), capacity) }
    }

    fn read_into<'a>(&self, buffer: &'a mut [u8], selected: bool) -> Result<&'a str> {
        let n = self.read(buffer, selected) as usize;
        if n > super::MAX_TEXT_BYTES {
            return Err(Error::TextArea);
        }
        let bytes = buffer.get(..n).ok_or(Error::TextArea)?;
        std::str::from_utf8(bytes).map_err(|_| Error::TextArea)
    }

    /// Copy just the selection in document order. Empty if nothing is selected.
    pub fn selected_text(&self) -> Result<String> {
        copy_editor_text(super::MAX_TEXT_BYTES, Error::TextArea, |buf| {
            self.read(buf, true)
        })
    }

    /// Copy the selection into reusable storage. A short buffer is untouched
    /// and returns [Error::TextArea]. Use `state()?.selection.len()` to size it.
    pub fn selected_text_into<'a>(&self, buffer: &'a mut [u8]) -> Result<&'a str> {
        self.read_into(buffer, true)
    }

    /// Inspect the submission guard without copying the draft.
    pub fn submission_state(&self) -> SubmissionState {
        // SAFETY: the editor lives for the duration of this read.
        match unsafe { ffi::tidal_textarea_submission_state(self.handle.as_ptr()) } {
            1 => SubmissionState::Ready,
            2 => SubmissionState::PendingPaste,
            3 => SubmissionState::Rejected,
            _ => SubmissionState::Invalid,
        }
    }

    /// Use for button state. Use [Self::submission] when accepting the draft.
    pub fn can_submit(&self) -> bool {
        self.submission_state() == SubmissionState::Ready
    }

    /// Copy the accepted draft. Pending pastes and rejected input return
    /// `None` immediately, even before the next draw.
    pub fn submission(&self) -> Result<Option<String>> {
        let read = |buf: &mut [u8]| {
            // SAFETY: the editor is live and the buffer is writable for its length,
            // bounded by MAX_TEXT_BYTES. A short buffer is never written.
            unsafe {
                ffi::tidal_textarea_submission(
                    self.handle.as_ptr(),
                    buf.as_mut_ptr(),
                    buf.len() as u32,
                )
            }
        };
        let n = read(&mut []);
        if n == u32::MAX {
            return Ok(None);
        }
        copy_sized_text(n as usize, super::MAX_TEXT_BYTES, Error::TextArea, read).map(Some)
    }

    /// Explicitly keep the current draft. Returns true only when clearing
    /// a rejection. Never ends a pending paste or marks the draft saved.
    pub fn acknowledge_rejection(&mut self) -> bool {
        // SAFETY: exclusive access to a live editor.
        unsafe { ffi::tidal_textarea_acknowledge_rejection(self.handle.as_ptr()) == 1 }
    }

    /// Copy the document, excluding any paste in progress. For a submit
    /// action use [Self::submission] to avoid sending stale text.
    pub fn text(&self) -> Result<String> {
        copy_editor_text(super::MAX_TEXT_BYTES, Error::TextArea, |buf| {
            self.read(buf, false)
        })
    }

    /// Committed document length in UTF-8 bytes, without copying the text.
    pub fn text_len(&self) -> Result<usize> {
        let n = self.read(&mut [], false) as usize;
        (n <= super::MAX_TEXT_BYTES)
            .then_some(n)
            .ok_or(Error::TextArea)
    }

    /// Copy the committed document into reusable storage and borrow the filled
    /// prefix. A short buffer is untouched and returns [Error::TextArea].
    ///
    /// ```
    /// use tidal_kit::TextArea;
    /// let mut draft = TextArea::new("海", 256)?;
    /// let mut bytes = vec![0; draft.text_len()?];
    /// let snapshot = draft.text_into(&mut bytes)?;
    /// draft.insert("辺")?;
    /// assert_eq!(snapshot, "海"); // The snapshot borrows only the buffer.
    /// bytes.resize(draft.text_len()?, 0);
    /// assert_eq!(draft.text_into(&mut bytes)?, "海辺");
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn text_into<'a>(&self, buffer: &'a mut [u8]) -> Result<&'a str> {
        self.read_into(buffer, false)
    }

    /// Read cursor and selection without copying the document.
    pub fn state(&self) -> Result<TextAreaState> {
        let mut words = [0; 5];
        // SAFETY: five writable host-endian words, separate from the live editor.
        if unsafe { ffi::tidal_textarea_state(self.handle.as_ptr(), words.as_mut_ptr()) } != 1 {
            return Err(Error::TextArea);
        }
        let [row, column, line_count, start, end] = words;
        Ok(TextAreaState {
            row,
            column,
            line_count,
            selection: start as usize..end as usize,
        })
    }

    /// Forward the whole paste sequence, focus changes and absolute mouse events.
    pub fn handle(&mut self, event: Event) -> Result<EditResult> {
        let Some(words) = event.words() else {
            return Ok(EditResult::Ignored);
        };
        let raw = words.map(u32::to_le);
        // SAFETY: six aligned words, read only during this call.
        EditResult::decode(unsafe { ffi::tidal_textarea_event(self.handle.as_ptr(), raw.as_ptr()) })
    }

    /// Update the mouse hit area and paint. Losing focus cancels a pending paste.
    pub fn draw(&mut self, ui: &mut Tidal, area: Rect, focused: bool, theme: Theme) -> Result<()> {
        // SAFETY: both handles are live, distinct and exclusively borrowed.
        drawn(unsafe {
            ffi::tidal_textarea_draw(
                self.handle.as_ptr(),
                ui.ctx.as_ptr(),
                &area,
                focused.into(),
                &theme,
            )
        })
    }

    /// Paint the editor with a design system and update its hit area.
    /// Use the default state, [DesignState::FOCUSED] or [DesignState::DISABLED].
    /// Disabled wins over focus. The host must stop routing events to disabled editors.
    pub fn draw_styled(
        &mut self,
        ui: &mut Tidal,
        area: Rect,
        state: DesignState,
        system: &DesignSystem<'_>,
    ) -> Result<()> {
        system.with_system(|raw| {
            // SAFETY: both handles are exclusive. The system and style
            // patches stay live for this synchronous call.
            drawn(unsafe {
                ffi::tidal_textarea_draw_styled(
                    self.handle.as_ptr(),
                    ui.ctx.as_ptr(),
                    &area,
                    raw,
                    state.bits(),
                )
            })
        })
    }
}

/// Unsigned magnitudes above and below a common axis. A fully muted group
/// carries an x on the axis.
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Bar {
    pub up: u32,
    pub down: u32,
    pub muted: bool,
}

/// Default to a linear scale with color and no selection.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct BarOptions {
    /// Zero-based index in the source slice.
    pub selected: Option<usize>,
    /// Scale both directions by log2(1 + value).
    pub logarithmic: bool,
    /// Use explicit directional glyphs for colorless terminals.
    pub monochrome: bool,
}

/// Geometry of the last draw, independent of the input and screen.
/// Draw again after resizing.
#[repr(C)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct Plot {
    pub area: Rect,
    pub count: u32,
    pub columns: u32,
    /// Absolute row of the axis when columns is nonzero.
    pub axis: u32,
}

impl Plot {
    /// Half-open source range at absolute, zero-based grid coordinates.
    pub fn at(&self, x: u32, y: u32) -> Option<std::ops::Range<usize>> {
        let mut hit = ffi::BarRange::default();
        // SAFETY: a borrowed value and a distinct writable output record.
        let ok = unsafe { ffi::tidal_plot_at(self, x, y, &mut hit) };
        (ok == 1).then_some(hit.first as usize..hit.end as usize)
    }

    /// Full hit target of a zero-based source item, including the trailing gap.
    pub fn band(&self, index: usize) -> Option<Rect> {
        let index = u32::try_from(index).ok()?;
        let mut area = Rect::default();
        // SAFETY: a borrowed value and a distinct writable rectangle.
        let ok = unsafe { ffi::tidal_plot_band(self, index, &mut area) };
        (ok == 1).then_some(area)
    }
}

impl Tidal {
    /// Draw up to 131,072 paired magnitudes with Dusk colors. Adjacent
    /// samples are grouped when the clipped area has too few columns.
    pub fn diverging_bars(
        &mut self,
        area: Rect,
        bars: &[Bar],
        options: BarOptions,
    ) -> Result<Plot> {
        if bars.len() > 131_072 || options.selected.is_some_and(|i| i >= bars.len()) {
            return Err(Error::InvalidBars);
        }
        let opts = ffi::BarOptions {
            selected: options.selected.map_or(0, |i| i as u32 + 1),
            logarithmic: options.logarithmic.into(),
            monochrome: options.monochrome.into(),
        };
        let mut plot = Plot::default();
        // SAFETY: repr(C) bars use a one-byte bool matching uint8_t. Inputs
        // are borrowed only for the call and the count fits u32.
        drawn(unsafe {
            ffi::tidal_diverging_bars(
                self.ctx.as_ptr(),
                &area,
                bars.as_ptr(),
                bars.len() as u32,
                &opts,
                &mut plot,
            )
        })?;
        Ok(plot)
    }
}
