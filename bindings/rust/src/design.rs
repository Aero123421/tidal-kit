//! Shared widget colors and interaction styles for custom controls.
use crate::{
    check_abi, ffi, size, Error, Rect, Result, Style, StylePatch, Theme, Tidal, MAX_TEXT_BYTES,
};
use std::ops::{BitOr, BitOrAssign, Range};

/// Starting palettes for [Theme::preset].
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum ThemePreset {
    #[default]
    Default,
    Dusk,
    HighContrastDark,
    HighContrastLight,
    Paper,
    Harbor,
}

/// Semantic role of a cell in a control.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DesignRole {
    Text,
    Muted,
    Accent,
    Border,
    Surface,
    Control,
    Keycap,
    Selection,
    Progress,
}

/// Combine flags with `|`. The default is idle.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct DesignState(u32);

impl DesignState {
    pub const HOVERED: Self = Self(1);
    pub const SELECTED: Self = Self(2);
    pub const FOCUSED: Self = Self(4);
    pub const PRESSED: Self = Self(8);
    pub const DISABLED: Self = Self(16);

    pub(crate) fn bits(self) -> u32 {
        self.0
    }
}

impl BitOr for DesignState {
    type Output = Self;
    fn bitor(self, rhs: Self) -> Self {
        Self(self.0 | rhs.0)
    }
}

impl BitOrAssign for DesignState {
    fn bitor_assign(&mut self, rhs: Self) {
        self.0 |= rhs.0;
    }
}

impl Theme {
    /// Load an editable palette once and reuse it for drawing.
    pub fn preset(preset: ThemePreset) -> Result<Self> {
        check_abi()?;
        let mut theme = Self::default();
        // SAFETY: the exclusive C-layout output lives through the call.
        if unsafe { ffi::tidal_theme_preset(preset as u32, &mut theme) } == 1 {
            Ok(theme)
        } else {
            Err(Error::InvalidTheme)
        }
    }

    /// Resolve colors and monochrome attributes. Disabled takes precedence
    /// over pressed, then focused. Colors must fit in 24 bits.
    pub fn style(self, role: DesignRole, state: DesignState) -> Result<Style> {
        check_abi()?;
        let mut style = Style::default();
        // SAFETY: the two C-layout values are disjoint and no pointer is retained.
        if unsafe { ffi::tidal_design_style(&self, role as u32, state.0, &mut style) } == 1 {
            Ok(style)
        } else {
            Err(Error::InvalidTheme)
        }
    }
}

/// Parts styled independently by [DesignSystem]. A row uses separate
/// background, label, metadata and focus marker styles.
#[repr(u32)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum DesignPart {
    Body,
    Title,
    Secondary,
    Accent,
    Rule,
    Row,
    Marker,
    LineNumber,
    Match,
    Success,
    Warning,
    Danger,
    Field,
    Button,
    Tab,
    Header,
    Footer,
}

/// Default horizontal spacing, before per-system overrides.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum Density {
    #[default]
    Regular,
    Compact,
    Spacious,
}

/// Shared palette, spacing and optional style overrides. Defaults to Harbor.
/// Each part may occur once. Patches apply after the interaction state.
///
/// ```
/// use tidal_kit::{DesignSystem, DesignState, Tidal, WorkspaceRow};
/// let mut ui = Tidal::new(96, 10)?;
/// let system = DesignSystem::default();
/// let panes = system.split(ui.area(), Default::default())?;
/// let row = WorkspaceRow {
///     label: "東京.txt", meta: "4 KiB",
///     state: DesignState::SELECTED | DesignState::FOCUSED,
///     ..Default::default()
/// };
/// let bounds = system.measure_row(panes.list, &row)?;
/// assert_eq!(ui.workspace_row(panes.list, &row, &system)?, bounds);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct DesignSystem<'a> {
    pub theme: Option<Theme>,
    pub density: Density,
    pub styles: &'a [(DesignPart, StylePatch)],
    pub inset_cells: Option<u32>,
    pub gap_cells: Option<u32>,
}

/// Widths in cells. Below the breakpoint, show just the list unless
/// `detail_only` is set. The default split uses 40% for the list.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct WorkspaceOptions {
    pub breakpoint: u32,
    pub minimum: u32,
    pub maximum: u32,
    pub percent: u32,
    pub detail_only: bool,
}

impl Default for WorkspaceOptions {
    fn default() -> Self {
        Self {
            breakpoint: 80,
            minimum: 30,
            maximum: 52,
            percent: 40,
            detail_only: false,
        }
    }
}

/// Absolute pane bounds. The list has zero width in detail-only mode.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Workspace {
    pub list: Rect,
    pub detail: Option<Rect>,
}

/// A single-line title with a leading context and trailing metadata.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct WorkspaceHeading<'a> {
    pub title: &'a str,
    pub context: &'a str,
    pub meta: &'a str,
    /// None inherits the system inset.
    pub inset: Option<u32>,
}

/// One indivisible phrase on a [status line](Tidal::workspace_status).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StatusFact<'a> {
    /// A single line containing at least one visible glyph.
    pub text: &'a str,
    /// Optional shorter phrase. An empty string uses only the full text.
    pub short: &'a str,
    pub part: DesignPart,
    /// Higher priorities fit first. Earlier entries win ties.
    pub priority: u8,
    /// Align to the right. Each edge retains its original order.
    pub trailing: bool,
    /// Minimum width in cells (0..=8192). All reservations drop together
    /// if they would prevent a phrase from fitting.
    pub reserve_cells: u32,
}

impl<'a> StatusFact<'a> {
    /// A leading phrase in the secondary style.
    pub const fn new(text: &'a str) -> Self {
        Self {
            text,
            short: "",
            part: DesignPart::Secondary,
            priority: 0,
            trailing: false,
            reserve_cells: 0,
        }
    }

    fn raw(self) -> ffi::StatusFact {
        ffi::StatusFact {
            text: self.text.as_ptr(),
            text_len: self.text.len() as u32,
            short_text: self.short.as_ptr(),
            short_len: self.short.len() as u32,
            part: self.part as u32,
            priority: self.priority.into(),
            trailing: self.trailing.into(),
            reserve_cells: self.reserve_cells,
        }
    }
}

/// Which spelling of a [StatusFact] fits.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum StatusForm {
    Hidden,
    Full,
    Short,
}

/// Absolute text bounds without reserved padding. Hidden slots have zero bounds.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StatusSlot {
    pub bounds: Rect,
    pub form: StatusForm,
}

/// A single-line record. Strings are borrowed only for measurement or drawing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct WorkspaceRow<'a> {
    pub label: &'a str,
    pub meta: &'a str,
    pub state: DesignState,
    pub strong: bool,
    /// Hide metadata before reducing the label column below this width.
    pub minimum: u32,
    /// Half-open UTF-8 byte range in the label, as returned by [crate::find].
    /// Both `None` and the empty query result `Some(0..0)` omit highlighting.
    pub matched: Option<Range<usize>>,
}

impl Default for WorkspaceRow<'_> {
    fn default() -> Self {
        Self {
            label: "",
            meta: "",
            state: DesignState::default(),
            strong: false,
            minimum: 12,
            matched: None,
        }
    }
}

/// Absolute column bounds. Hidden metadata has zero width.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct RowLayout {
    pub label: Rect,
    pub meta: Rect,
    /// Width of the full label before clipping.
    pub label_cells: u32,
    pub clipped: bool,
}

impl DesignSystem<'_> {
    // Keep the converted patches on the stack and their pointers local to
    // the synchronous call. No Rust enum, Option or bool crosses the ABI.
    pub(crate) fn with_system<T>(&self, call: impl FnOnce(&ffi::System) -> Result<T>) -> Result<T> {
        check_abi()?;
        let mut patches = [ffi::PartPatch::default(); DesignPart::Footer as usize + 1];
        if self.styles.len() > patches.len() {
            return Err(Error::InvalidTheme);
        }
        for (out, &(part, patch)) in patches.iter_mut().zip(self.styles) {
            // A supplied u32::MAX must not alias the absent-color sentinel.
            if patch.fg.is_some_and(|c| c > 0xffffff) || patch.bg.is_some_and(|c| c > 0xffffff) {
                return Err(Error::InvalidTheme);
            }
            *out = ffi::PartPatch {
                part: part as u32,
                fg: patch.fg.unwrap_or(u32::MAX),
                bg: patch.bg.unwrap_or(u32::MAX),
                opacity: patch.opacity.into(),
                add: patch.add.0,
                remove: patch.remove.0,
            };
        }
        call(&ffi::System {
            density: self.density as u32,
            flags: self.theme.is_some() as u32
                | (self.inset_cells.is_some() as u32) << 1
                | (self.gap_cells.is_some() as u32) << 2,
            theme: self.theme.unwrap_or_default(),
            inset_cells: self.inset_cells.unwrap_or_default(),
            gap_cells: self.gap_cells.unwrap_or_default(),
            styles: patches.as_ptr(),
            count: self.styles.len() as u32,
        })
    }

    /// Resolve a part without a screen.
    pub fn style(&self, part: DesignPart, state: DesignState) -> Result<Style> {
        self.with_system(|system| {
            let mut out = Style::default();
            // SAFETY: borrowed system and disjoint C-layout output.
            let ok = unsafe { ffi::tidal_system_style(system, part as u32, state.0, &mut out) };
            (ok == 1).then_some(out).ok_or(Error::InvalidTheme)
        })
    }

    /// Return (inset per side, gap between panes), clamped to width.
    pub fn spacing(&self, width: u32) -> Result<(u32, u32)> {
        self.with_system(|system| {
            let mut out = [0; 2];
            // SAFETY: exactly two writable u32s, disjoint from system.
            let ok = unsafe { ffi::tidal_system_spacing(system, width, out.as_mut_ptr()) };
            (ok == 1)
                .then_some((out[0], out[1]))
                .ok_or(Error::InvalidLayout)
        })
    }

    /// Split an absolute area without a screen. Exclusive ends must fit in 8192.
    pub fn split(&self, area: Rect, options: WorkspaceOptions) -> Result<Workspace> {
        let options = ffi::WorkspaceOptions {
            breakpoint: options.breakpoint,
            minimum: options.minimum,
            maximum: options.maximum,
            percent: options.percent,
            detail_only: options.detail_only.into(),
        };
        self.with_system(|system| {
            let mut out = ffi::Workspace::default();
            // SAFETY: all inputs live through the call and out is exclusive.
            let ok = unsafe { ffi::tidal_workspace_split(&area, system, &options, &mut out) };
            (ok == 1)
                .then_some(Workspace {
                    list: out.list,
                    detail: (out.has_detail != 0).then_some(out.detail),
                })
                .ok_or(Error::InvalidLayout)
        })
    }

    /// Measure a [status line](Tidal::workspace_status) without a screen.
    /// Supply the visible area to match a clipped draw.
    pub fn measure_status(&self, area: Rect, facts: &[StatusFact<'_>]) -> Result<Vec<StatusSlot>> {
        self.status(None, area, facts)
    }

    fn status(
        &self,
        ui: Option<&mut Tidal>,
        area: Rect,
        facts: &[StatusFact<'_>],
    ) -> Result<Vec<StatusSlot>> {
        const MAX_FACTS: usize = 64;
        if facts.len() > MAX_FACTS {
            return Err(Error::InvalidLayout);
        }
        let mut raw = [StatusFact::new("").raw(); MAX_FACTS];
        let mut remaining = MAX_TEXT_BYTES;
        for (dest, fact) in raw.iter_mut().zip(facts) {
            remaining = remaining
                .checked_sub(fact.text.len())
                .and_then(|n| n.checked_sub(fact.short.len()))
                .ok_or(Error::TextTooLong)?;
            *dest = fact.raw();
        }
        self.with_system(|system| {
            let mut slots = Vec::new();
            slots
                .try_reserve_exact(facts.len())
                .map_err(|_| Error::Allocation)?;
            let mut out = [ffi::StatusSlot::default(); MAX_FACTS];
            let ctx = ui.map_or(std::ptr::null_mut(), |ui| ui.ctx.as_ptr());
            // SAFETY: null measures, otherwise the screen is exclusive. Both arrays
            // cover count entries and the bounded strings live through the call.
            let ok = unsafe {
                ffi::tidal_workspace_status(
                    ctx,
                    &area,
                    system,
                    raw.as_ptr(),
                    facts.len() as u32,
                    out.as_mut_ptr(),
                )
            };
            if ok != 1 {
                return Err(Error::InvalidLayout);
            }
            for slot in &out[..facts.len()] {
                slots.push(StatusSlot {
                    bounds: slot.bounds,
                    form: match slot.form {
                        0 => StatusForm::Hidden,
                        1 => StatusForm::Full,
                        2 => StatusForm::Short,
                        _ => return Err(Error::WrongAbi),
                    },
                });
            }
            Ok(slots)
        })
    }

    /// Measure one row without a screen. Pass the visible area to match a clipped draw.
    pub fn measure_row(&self, area: Rect, row: &WorkspaceRow<'_>) -> Result<RowLayout> {
        self.row(None, area, row)
    }

    fn row(&self, ui: Option<&mut Tidal>, area: Rect, row: &WorkspaceRow<'_>) -> Result<RowLayout> {
        if row.label.len().saturating_add(row.meta.len()) > MAX_TEXT_BYTES {
            return Err(Error::TextTooLong);
        }
        let (match_start, match_end) = match &row.matched {
            None | Some(Range { start: 0, end: 0 }) => (0, 0),
            Some(r) if !r.is_empty() && row.label.get(r.clone()).is_some() => {
                (r.start as u32, r.end as u32)
            }
            _ => return Err(Error::InvalidLayout),
        };
        let raw = ffi::Row {
            label: row.label.as_ptr(),
            label_len: row.label.len() as u32,
            meta: row.meta.as_ptr(),
            meta_len: row.meta.len() as u32,
            state: row.state.0,
            strong: row.strong.into(),
            minimum: row.minimum,
            match_start,
            match_end,
        };
        self.with_system(|system| {
            let mut out = ffi::RowLayout::default();
            let ctx = ui.map_or(std::ptr::null_mut(), |ui| ui.ctx.as_ptr());
            // SAFETY: null requests measurement. Otherwise the screen is exclusive.
            // Both string slices are live, length-checked and borrowed synchronously.
            let ok = unsafe { ffi::tidal_workspace_row(ctx, &area, system, &raw, &mut out) };
            (ok == 1)
                .then_some(RowLayout {
                    label: out.label,
                    meta: out.meta,
                    label_cells: out.label_cells,
                    clipped: out.clipped != 0,
                })
                .ok_or(Error::InvalidLayout)
        })
    }
}

impl Tidal {
    /// Clear a clipped panel, draw the title and return the inner absolute bounds.
    pub fn workspace_panel(
        &mut self,
        area: Rect,
        title: &str,
        system: &DesignSystem<'_>,
    ) -> Result<Rect> {
        let len = size(title)?;
        system.with_system(|raw| {
            let mut inside = Rect::default();
            // SAFETY: exclusive surface, separate output and a live UTF-8 slice.
            let ok = unsafe {
                ffi::tidal_workspace_panel(
                    self.ctx.as_ptr(),
                    &area,
                    raw,
                    title.as_ptr(),
                    len,
                    &mut inside,
                )
            };
            (ok == 1).then_some(inside).ok_or(Error::InvalidLayout)
        })
    }

    /// Paint the first line. Combined UTF-8 text is limited to 1 MiB.
    pub fn workspace_heading(
        &mut self,
        area: Rect,
        heading: &WorkspaceHeading<'_>,
        system: &DesignSystem<'_>,
    ) -> Result<()> {
        if heading.inset == Some(u32::MAX) {
            return Err(Error::InvalidLayout);
        }
        if heading
            .title
            .len()
            .saturating_add(heading.context.len())
            .saturating_add(heading.meta.len())
            > MAX_TEXT_BYTES
        {
            return Err(Error::TextTooLong);
        }
        let heading = ffi::Heading {
            title: heading.title.as_ptr(),
            title_len: heading.title.len() as u32,
            context: heading.context.as_ptr(),
            context_len: heading.context.len() as u32,
            meta: heading.meta.as_ptr(),
            meta_len: heading.meta.len() as u32,
            inset: heading.inset.unwrap_or(u32::MAX),
        };
        system.with_system(|raw| {
            // SAFETY: exclusive surface and live, bounded input slices.
            let ok =
                unsafe { ffi::tidal_workspace_heading(self.ctx.as_ptr(), &area, raw, &heading) };
            (ok == 1).then_some(()).ok_or(Error::InvalidLayout)
        })
    }

    /// Replace only the first clipped line with up to 64 status phrases.
    /// Return one slot per input, including hidden facts. An empty slice clears the line.
    /// Use visible single-line text, at most 1 MiB total including short forms.
    ///
    /// ```
    /// use tidal_kit::{DesignPart, DesignSystem, StatusFact, StatusForm, Tidal};
    /// let mut ui = Tidal::new(9, 1)?;
    /// let system = DesignSystem::default();
    /// let facts = [
    ///     StatusFact { short: "OK", part: DesignPart::Success, ..StatusFact::new("Connected") },
    ///     StatusFact { trailing: true, priority: 1, ..StatusFact::new("3 jobs") },
    /// ];
    /// let slots = ui.workspace_status(ui.area(), &facts, &system)?;
    /// assert_eq!(slots, system.measure_status(ui.area(), &facts)?);
    /// assert_eq!(slots[0].form, StatusForm::Short);
    /// assert_eq!(ui.snapshot()?, "OK 3 jobs");
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn workspace_status(
        &mut self,
        area: Rect,
        facts: &[StatusFact<'_>],
        system: &DesignSystem<'_>,
    ) -> Result<Vec<StatusSlot>> {
        system.status(Some(self), area, facts)
    }

    /// Paint one row and return the same absolute geometry as [DesignSystem::measure_row].
    pub fn workspace_row(
        &mut self,
        area: Rect,
        row: &WorkspaceRow<'_>,
        system: &DesignSystem<'_>,
    ) -> Result<RowLayout> {
        system.row(Some(self), area, row)
    }
}
