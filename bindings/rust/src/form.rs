//! Responsive labels and status messages around a single-row control.
use crate::{check_abi, ffi, Error, Rect, Result, Theme, Tidal, MAX_TEXT_BYTES};
use std::ptr;

/// Status markers remain visible in monochrome when there is room.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum FormStatus {
    /// No marker.
    #[default]
    Normal,
    /// `~`
    Pending,
    /// `+`
    Valid,
    /// `!` with reverse video.
    Invalid,
}

/// Surround a field or another one-line control with two literal, single-line
/// strings. The default uses an empty label and message and no marker.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct FormRow<'a> {
    pub label: &'a str,
    pub message: &'a str,
    pub status: FormStatus,
    /// Minimum label column width. Use the widest caption to align a group.
    pub label_width: u32,
    /// Stack when fewer input columns would remain. Zero selects 12.
    pub min_input: u32,
    /// Keep space for both marker and message as validation results change.
    pub reserve_message: bool,
}

/// Cell rectangles relative to the clipped row origin. Hidden parts have
/// zero width. The control owns the input cells and its text cursor.
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct FormLayout {
    pub label: Rect,
    pub input: Rect,
    pub message: Rect,
    pub marker: Rect,
    /// Rows wanted at this width, even when fewer rows are available.
    pub height: u32,
    /// True when the label appears above the control.
    pub stacked: bool,
    pub label_clipped: bool,
    pub message_clipped: bool,
}

/// Measure without a screen. Pass zero height to request only the desired
/// [FormLayout::height]. Each dimension must be in 0..=8192. Invalid dimensions
/// or over 1 MiB of combined UTF-8 text return [Error::InvalidForm].
pub fn layout_form_row(width: u32, height: u32, row: FormRow<'_>) -> Result<FormLayout> {
    check_abi()?;
    form_row(None, Rect::new(0, 0, width, height), row, Theme::default())
}

impl Tidal {
    /// Draw the label, marker and message around a single-row input. Returns
    /// local rectangles for the visible area. With only two rows, the label
    /// and message can share a line above the input. With just one, the input
    /// takes priority. A combined text length over 1 MiB returns
    /// [Error::InvalidForm] without drawing.
    ///
    /// ```
    /// use tidal_kit::{layout_form_row, Field, FormRow, Rect, Theme, Tidal};
    /// let mut ui = Tidal::new(24, 5)?;
    /// let row = FormRow { label: "Name", reserve_message: true, ..Default::default() };
    /// let height = layout_form_row(16, 0, row)?.height;
    /// let area = Rect::new(2, 1, 16, height);
    /// let theme = Theme::default();
    /// let layout = ui.form_row(area, row, theme)?;
    /// let input = ui.view(area).view(layout.input).bounds();
    /// let mut name = Field::new("Ada", 64)?;
    /// name.draw(&mut ui, input, "", true, theme)?;
    /// assert_eq!(input, Rect::new(2, 2, 16, 1));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn form_row(&mut self, area: Rect, row: FormRow<'_>, theme: Theme) -> Result<FormLayout> {
        form_row(Some(self), area, row, theme)
    }
}

fn form_row(
    ui: Option<&mut Tidal>,
    area: Rect,
    row: FormRow<'_>,
    theme: Theme,
) -> Result<FormLayout> {
    if row.label.len().saturating_add(row.message.len()) > MAX_TEXT_BYTES {
        return Err(Error::InvalidForm);
    }
    let options = ffi::FormOptions {
        label_width: row.label_width,
        min_input: row.min_input,
        status: row.status as u32,
        reserve_message: row.reserve_message.into(),
    };
    let mut out = ffi::FormLayout::default();
    // SAFETY: the optional screen is exclusively borrowed, both string lengths
    // fit in u32 and the disjoint C-layout output lives through the call.
    // Native code retains no pointers.
    let ok = unsafe {
        ffi::tidal_form_row(
            ui.map_or(ptr::null_mut(), |ui| ui.ctx.as_ptr()),
            &area,
            row.label.as_ptr(),
            row.label.len() as u32,
            row.message.as_ptr(),
            row.message.len() as u32,
            &options,
            &theme,
            &mut out,
        )
    };
    if ok != 1 {
        return Err(Error::InvalidForm);
    }
    Ok(FormLayout {
        label: out.label,
        input: out.input,
        message: out.message,
        marker: out.marker,
        height: out.height,
        stacked: out.stacked != 0,
        label_clipped: out.label_clipped != 0,
        message_clipped: out.message_clipped != 0,
    })
}
