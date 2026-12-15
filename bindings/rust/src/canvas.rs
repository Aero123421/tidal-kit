//! Compose controls in clipped, local coordinates on one cell grid.
use crate::{
    ffi, widgets::drawn, Align, AnsiOptions, Attrs, ButtonState, Cell, DesignSystem, Document,
    DocumentSpan, Error, FormLayout, FormRow, Hint, HintBarLayout, HintBarOptions, HintGuideLayout,
    HintGuideOptions, HintLayout, HintStyle, ImageMetrics, ImageOptions, IndexedAnsiLine,
    IndexedAnsiOptions, Layer, LayerOptions, Rect, Result, Style, Theme, Tidal, Wrap,
};

impl Rect {
    /// Trim `dx` cells from both sides and `dy` from top and bottom.
    /// Excess padding produces an empty rectangle within the original bounds.
    #[must_use]
    pub fn inset(self, dx: u32, dy: u32) -> Self {
        Self::new(
            self.x.saturating_add(dx.min(self.w)),
            self.y.saturating_add(dy.min(self.h)),
            self.w.saturating_sub(dx).saturating_sub(dx),
            self.h.saturating_sub(dy).saturating_sub(dy),
        )
    }

    /// Intersect rectangles in the same coordinate system. The right and
    /// bottom edges are exclusive and saturate at `u32::MAX`.
    #[must_use]
    pub fn intersection(self, other: Self) -> Self {
        let right = self
            .x
            .saturating_add(self.w)
            .min(other.x.saturating_add(other.w));
        let bottom = self
            .y
            .saturating_add(self.h)
            .min(other.y.saturating_add(other.h));
        let x = self.x.max(other.x).min(right);
        let y = self.y.max(other.y).min(bottom);
        Self::new(x, y, right - x, bottom - y)
    }

    pub const fn is_empty(self) -> bool {
        self.w == 0 || self.h == 0
    }
}

/// A partial style update. Omitted colors keep their current values.
/// The default patch leaves the entire style unchanged.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct StylePatch {
    /// Foreground RGB in 0x000000..=0xffffff.
    pub fg: Option<u32>,
    /// Background RGB in 0x000000..=0xffffff.
    pub bg: Option<u32>,
    /// Blend supplied colors in sRGB byte space. Defaults to 255 (replace).
    /// At zero the attributes still apply.
    pub opacity: u8,
    /// Set these attributes after clearing [Self::remove].
    pub add: Attrs,
    pub remove: Attrs,
}

impl Default for StylePatch {
    fn default() -> Self {
        Self {
            fg: None,
            bg: None,
            opacity: 255,
            add: Attrs::default(),
            remove: Attrs::default(),
        }
    }
}

impl Tidal {
    /// Borrow a clipped part of the surface. All drawing in the returned
    /// [Canvas] is relative to its top left. No offscreen grid is allocated.
    pub fn view(&mut self, area: Rect) -> Canvas<'_> {
        let bounds = self.area().intersection(area);
        Canvas { ui: self, bounds }
    }

    /// Update complete glyphs in a clipped rectangle, preserving their text,
    /// pending image cells and the text cursor. Redraw the base before
    /// repeating a translucent patch, since each call blends again.
    /// Invalid RGB values return [Error::Render] without painting.
    pub fn restyle(&mut self, area: Rect, patch: StylePatch) -> Result<()> {
        // u32::MAX is reserved by the ABI for an omitted color.
        if patch.fg.is_some_and(|c| c > 0xffffff) || patch.bg.is_some_and(|c| c > 0xffffff) {
            return Err(Error::Render);
        }
        // SAFETY: exclusive surface and a borrowed C-layout area. All other
        // inputs are scalars and the native call keeps no references.
        drawn(unsafe {
            ffi::tidal_restyle(
                self.ctx.as_ptr(),
                &area,
                patch.fg.unwrap_or(u32::MAX),
                patch.bg.unwrap_or(u32::MAX),
                patch.opacity.into(),
                patch.add.0,
                patch.remove.0,
            )
        })
    }
}

/// An exclusive view of a [Tidal] grid. Drawing and inspection use local
/// coordinates. Use [Self::bounds] for absolute layout and focus registration.
///
/// New text fits whole glyphs. As on the full grid, overwriting one half
/// of an existing wide glyph clears its other half to a space in its old
/// style, even across a boundary. [Self::restyle] skips split glyphs.
///
/// ```
/// use tidal_kit::{Attrs, Rect, Style, StylePatch, Tidal};
/// let mut ui = Tidal::new(12, 1)?;
/// ui.text(4, 0, "Preview", Style::default())?;
/// let mut row = ui.view(Rect::new(0, 0, 4, 1));
/// assert_eq!(row.text(0, 0, "Ready 🌊", Style::default())?, 4);
/// row.restyle(row.area(), StylePatch { add: Attrs::BOLD, ..Default::default() })?;
/// assert_eq!(ui.snapshot()?.trim_end(), "ReadPreview");
/// # Ok::<(), tidal_kit::Error>(())
/// ```
///
/// A live child blocks use of the parent until the child's last use.
/// ```compile_fail
/// use tidal_kit::{Rect, Tidal};
/// let mut ui = Tidal::new(8, 2).unwrap();
/// let mut parent = ui.view(ui.area());
/// let child = parent.view(Rect::new(1, 0, 4, 1));
/// parent.fill(parent.area(), '.', Default::default());
/// assert!(child.cell_at(0, 0).is_some());
/// ```
///
/// The borrow cannot outlive the surface.
/// ```compile_fail
/// use tidal_kit::{Canvas, Tidal};
/// fn detached() -> Canvas<'static> {
///     let mut ui = Tidal::new(4, 1).unwrap();
///     ui.view(ui.area())
/// }
/// ```
pub struct Canvas<'a> {
    ui: &'a mut Tidal,
    bounds: Rect,
}

impl Canvas<'_> {
    /// The clipped rectangle in absolute screen cells.
    pub fn bounds(&self) -> Rect {
        self.bounds
    }

    /// The entire drawable rectangle in local cells, starting at (0, 0).
    pub fn area(&self) -> Rect {
        Rect::new(0, 0, self.bounds.w, self.bounds.h)
    }

    // Clip in local coordinates first. Only bounded offsets are added to
    // the origin, so even a request at u32::MAX cannot wrap into a sibling.
    fn absolute(&self, local: Rect) -> Rect {
        let r = self.area().intersection(local);
        Rect::new(self.bounds.x + r.x, self.bounds.y + r.y, r.w, r.h)
    }

    // Single-line methods have no height argument. Pass zero width outside
    // the view so they still validate their inputs without touching a sibling.
    fn row(&self, x: u32, y: u32, columns: u32) -> Rect {
        let mut r = self.absolute(Rect::new(x, y, columns, 1));
        if r.h == 0 {
            r.w = 0;
        }
        r
    }

    /// Reborrow a local rectangle, clipping it to this view.
    pub fn view(&mut self, local: Rect) -> Canvas<'_> {
        let bounds = self.absolute(local);
        Canvas {
            ui: self.ui,
            bounds,
        }
    }

    /// Trim this view on all sides. This consumes the view, so you can
    /// write `let mut inner = ui.view(panel).inset(1, 1);`.
    #[must_use]
    pub fn inset(mut self, dx: u32, dy: u32) -> Self {
        self.bounds = self.bounds.inset(dx, dy);
        self
    }

    /// Inspect a local cell. Returns None outside the view or on a pending image.
    pub fn cell_at(&self, x: u32, y: u32) -> Option<Cell> {
        let r = self.absolute(Rect::new(x, y, 1, 1));
        if r.is_empty() {
            return None;
        }
        self.ui.cell_at(r.x, r.y)
    }

    /// Tile a clipped rectangle. A final unpaired column of a wide fill
    /// becomes a space in the same style.
    pub fn fill(&mut self, area: Rect, ch: char, style: Style) {
        self.ui.fill(self.absolute(area), ch, style);
    }

    /// Capture a local rectangle. [Layer::bounds] gives its clipped position
    /// on the original screen. The layer does not borrow the canvas.
    pub fn capture_layer(&self, area: Rect) -> Result<Layer> {
        self.ui.capture_layer(self.absolute(area))
    }

    /// Like [Tidal::draw_layer], with the destination clipped to this view.
    pub fn draw_layer(&mut self, area: Rect, layer: &Layer, options: LayerOptions) -> Result<()> {
        self.ui.draw_layer(self.absolute(area), layer, options)
    }

    /// Measure the visible part of a local rectangle using [Tidal::measure_image].
    pub fn measure_image(&self, area: Rect) -> Option<ImageMetrics> {
        self.ui.measure_image(self.absolute(area))
    }

    /// Fit the source into the visible part of a local rectangle after
    /// clipping to this canvas. See [Tidal::draw_rgb] for source requirements.
    pub fn draw_rgb(
        &mut self,
        area: Rect,
        rgb: &[u8],
        width: u32,
        height: u32,
        options: ImageOptions,
    ) -> Result<()> {
        self.ui
            .draw_rgb(self.absolute(area), rgb, width, height, options)
    }

    /// Draw a search result using [Tidal::draw_excerpt] in local coordinates.
    pub fn draw_excerpt(
        &mut self,
        area: Rect,
        text: &str,
        hit: std::ops::Range<usize>,
        normal: Style,
        highlight: Style,
    ) -> Result<crate::Excerpt> {
        self.ui
            .draw_excerpt(self.absolute(area), text, hit, normal, highlight)
    }

    /// Apply [Tidal::restyle] to complete glyphs within a local rectangle.
    pub fn restyle(&mut self, area: Rect, patch: StylePatch) -> Result<()> {
        self.ui.restyle(self.absolute(area), patch)
    }

    /// Draw a single line up to the right edge. Returns columns written.
    pub fn text(&mut self, x: u32, y: u32, text: &str, style: Style) -> Result<u32> {
        self.text_clipped(x, y, self.bounds.w, text, style)
    }

    /// Like [Self::text] with an additional width limit.
    pub fn text_clipped(
        &mut self,
        x: u32,
        y: u32,
        columns: u32,
        text: &str,
        style: Style,
    ) -> Result<u32> {
        let r = self.row(x, y, columns);
        self.ui.text_clipped(r.x, r.y, r.w, text, style)
    }

    /// Like [Tidal::ansi_line], in local cells. Returns columns painted.
    /// Measure before scrolling with [crate::ansi_width] and the same tab stop.
    /// For untrusted logs use [crate::AnsiColors::Plain] and a trusted base style.
    pub fn ansi_line(
        &mut self,
        x: u32,
        y: u32,
        max_cells: u32,
        line: impl AsRef<[u8]>,
        options: AnsiOptions,
    ) -> Result<u32> {
        let r = self.row(x, y, max_cells);
        self.ui.ansi_line(r.x, r.y, r.w, line, options)
    }

    /// Like [Tidal::indexed_ansi_line], clipped to this view in local cells.
    pub fn indexed_ansi_line(
        &mut self,
        x: u32,
        y: u32,
        max_cells: u32,
        line: &IndexedAnsiLine,
        options: &IndexedAnsiOptions,
    ) -> Result<u32> {
        let r = self.row(x, y, max_cells);
        self.ui.indexed_ansi_line(r.x, r.y, r.w, line, options)
    }

    /// Like [Tidal::paragraph], wrapping at the clipped local width.
    pub fn paragraph(&mut self, area: Rect, text: &str, theme: Theme) -> Result<u32> {
        self.ui.paragraph(self.absolute(area), text, theme)
    }

    /// Like [Tidal::wrapped_text], returning visible rows from a zero-based
    /// visual row. Use the clipped child view's `area().w` with [crate::wrapped_height].
    pub fn wrapped_text(
        &mut self,
        area: Rect,
        text: &str,
        first_row: u32,
        wrap: Wrap,
        style: Style,
    ) -> Result<u32> {
        self.ui
            .wrapped_text(self.absolute(area), text, first_row, wrap, style)
    }

    /// Like [Tidal::markdown], clearing only the clipped local area.
    pub fn markdown(
        &mut self,
        area: Rect,
        text: &str,
        first_row: u32,
        theme: Theme,
    ) -> Result<u32> {
        self.ui
            .markdown(self.absolute(area), text, first_row, theme)
    }

    /// Clip [Document::draw] to a local rectangle without reflow. A highlight
    /// preserves tags. For [Document::hit], reflow to the clipped width before
    /// drawing, then use coordinates relative to the pane and add `first` to y.
    pub fn draw_document(
        &mut self,
        area: Rect,
        doc: &Document,
        first: u32,
        base: Style,
        highlight: Option<DocumentSpan>,
    ) -> Result<u32> {
        doc.draw(self.ui, self.absolute(area), first, base, highlight)
    }

    /// Align and ellipsize within the visible part of a local rectangle.
    pub fn label(&mut self, area: Rect, text: &str, align: Align, theme: Theme) -> Result<()> {
        self.ui.label(self.absolute(area), text, align, theme)
    }

    /// Like [Self::label] with explicit colors and attributes.
    pub fn label_style(
        &mut self,
        area: Rect,
        text: &str,
        align: Align,
        style: Style,
    ) -> Result<()> {
        self.ui.label_style(self.absolute(area), text, align, style)
    }

    /// Paint a [Tidal::button] within a local rectangle.
    pub fn button(&mut self, area: Rect, text: &str, focused: bool, theme: Theme) -> Result<()> {
        self.ui.button(self.absolute(area), text, focused, theme)
    }

    /// Paint a [Tidal::button_state] within a local rectangle.
    pub fn button_state(
        &mut self,
        area: Rect,
        text: &str,
        state: ButtonState,
        theme: Theme,
    ) -> Result<()> {
        self.ui
            .button_state(self.absolute(area), text, state, theme)
    }

    /// Paint a [Tidal::checkbox] on the rectangle's first visible row.
    pub fn checkbox(
        &mut self,
        area: Rect,
        text: &str,
        checked: bool,
        state: ButtonState,
        theme: Theme,
    ) -> Result<()> {
        self.ui
            .checkbox(self.absolute(area), text, checked, state, theme)
    }

    /// Like [Tidal::form_row], within this canvas. Use
    /// `canvas.view(area).view(layout.input).bounds()` for absolute input cells.
    pub fn form_row(&mut self, area: Rect, row: FormRow<'_>, theme: Theme) -> Result<FormLayout> {
        self.ui.form_row(self.absolute(area), row, theme)
    }

    /// Like [Tidal::present_hint_bar], clipped to this canvas. Use the
    /// returned layout with pointer coordinates local to the clipped bar.
    #[cfg(feature = "pixels")]
    pub fn present_hint_bar(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        options: HintBarOptions<'_>,
        scratch: &mut crate::PixelSurface,
    ) -> Result<HintBarLayout> {
        self.ui
            .present_hint_bar(self.absolute(area), items, options, scratch)
    }

    /// Like [Tidal::hint_guide], clipped to this canvas. The caption column
    /// is relative to the clipped guide.
    pub fn hint_guide(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        options: HintGuideOptions<'_>,
        system: &DesignSystem<'_>,
    ) -> Result<HintGuideLayout> {
        self.ui
            .hint_guide(self.absolute(area), items, options, system)
    }

    /// Like [Tidal::hint_bar]. Placements are local to the clipped bar.
    pub fn hint_bar(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        options: HintBarOptions<'_>,
    ) -> Result<HintBarLayout> {
        self.ui.hint_bar(self.absolute(area), items, options)
    }

    /// Like [Tidal::hints], with local coordinates. Span positions are
    /// relative to the first column of the clipped hint row.
    pub fn hints(
        &mut self,
        area: Rect,
        items: &[Hint<'_>],
        style: HintStyle,
    ) -> Result<HintLayout> {
        self.ui.hints(self.absolute(area), items, style)
    }

    /// Fill a fraction of the visible width of one row.
    pub fn progress(&mut self, x: u32, y: u32, width: u32, value: f32, style: Style) {
        let r = self.absolute(Rect::new(x, y, width, 1));
        if !r.is_empty() {
            self.ui.progress(r.x, r.y, r.w, value, style);
        }
    }
}
