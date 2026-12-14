use tidal_kit::{
    layout_form_row, Attrs, Error, Field, FormLayout, FormRow, FormStatus, Mode, Rect, Result,
    Style, Theme, Tidal, MAX_TEXT_BYTES,
};

fn pending() -> FormRow<'static> {
    FormRow {
        label: "名前",
        message: "検証中",
        status: FormStatus::Pending,
        min_input: 8,
        ..Default::default()
    }
}

#[test]
fn clipped_nested_row_matches_measurement_and_preserves_input() -> Result<()> {
    let mut ui = Tidal::new(18, 4)?;
    let theme = Theme::HIGH_CONTRAST_LIGHT;
    ui.fill(ui.area(), '.', Style::default());
    ui.set_text_cursor(Some((4, 2)))?;
    let expected = FormLayout {
        label: Rect::new(2, 0, 4, 1),
        input: Rect::new(0, 1, 14, 1),
        message: Rect::new(8, 0, 6, 1),
        marker: Rect::new(0, 0, 1, 1),
        height: 3,
        stacked: true,
        ..Default::default()
    };
    assert_eq!(layout_form_row(14, 0, pending())?.height, 3);
    assert_eq!(layout_form_row(14, 2, pending())?, expected);
    let mut pane = ui.view(Rect::new(1, 0, 15, 3));
    let area = Rect::new(1, 1, u32::MAX, u32::MAX);
    let layout = pane.form_row(area, pending(), theme)?;
    assert_eq!(layout, expected);
    let input = pane.view(area).view(layout.input).bounds();
    assert_eq!(input, Rect::new(2, 2, 14, 1));
    assert_eq!(ui.text_cursor(), Some((4, 2)));
    assert_eq!(
        ui.snapshot()?,
        "..................\n..~ 名前  検証中..\n..................\n.................."
    );
    assert_eq!(ui.cell_at(2, 1).unwrap().style.fg, theme.accent);
    assert_eq!(ui.cell_at(4, 1).unwrap().style.bg, theme.bg);
    assert_eq!(ui.cell_at(10, 1).unwrap().style.fg, theme.muted);
    let mut name = Field::new("Ada", 32)?;
    name.draw(&mut ui, input, "", true, theme)?;
    ui.form_row(Rect::new(2, 1, 14, 2), pending(), theme)?;
    assert_eq!(ui.text_cursor(), Some((5, 2)));
    assert_eq!(ui.snapshot()?.lines().nth(2), Some("..Ada           .."));
    Ok(())
}

#[test]
fn one_more_column_moves_the_label_beside_the_control() -> Result<()> {
    let row = pending();
    let expected = FormLayout {
        label: Rect::new(0, 0, 4, 1),
        input: Rect::new(7, 0, 8, 1),
        message: Rect::new(7, 1, 8, 1),
        marker: Rect::new(5, 0, 1, 1),
        height: 2,
        ..Default::default()
    };
    assert_eq!(layout_form_row(15, 2, row)?, expected);
    let mut ui = Tidal::new(15, 2)?;
    let theme = Theme::default();
    let area = Rect::new(0, 0, 24, 4);
    assert_eq!(ui.form_row(area, row, theme)?, expected);
    ui.resize(14, 1)?;
    let narrow = ui.form_row(area, row, theme)?;
    assert_eq!(narrow, layout_form_row(14, 1, row)?);
    assert!(narrow.label_clipped && narrow.message_clipped && !narrow.stacked);
    assert_eq!(narrow.input, Rect::new(6, 0, 8, 1));
    assert_eq!(ui.cell_at(0, 0).unwrap().text(), "名");
    assert_eq!(ui.cell_at(2, 0).unwrap().text(), "…");
    assert_eq!(layout_form_row(0, 1, row)?.height, 0);
    let tiny = layout_form_row(2, 1, row)?;
    assert_eq!(tiny.input, Rect::new(0, 0, 2, 1));
    assert!(tiny.marker.is_empty());
    Ok(())
}

#[test]
fn aligned_inputs_stay_put_as_validation_changes_in_mono() -> Result<()> {
    let mut ui = Tidal::new(21, 2)?;
    ui.set_mode(Mode::Mono)?;
    let base = FormRow {
        label: "ID",
        label_width: 6,
        reserve_message: true,
        ..Default::default()
    };
    let initial = layout_form_row(21, 2, base)?;
    assert_eq!(initial.input, Rect::new(9, 0, 12, 1));
    assert_eq!(initial.height, 2);
    assert!(layout_form_row(20, 2, base)?.stacked);
    assert_eq!(
        layout_form_row(
            21,
            2,
            FormRow {
                label: "Member",
                ..base
            }
        )?,
        initial
    );
    for (status, marker) in [
        (FormStatus::Pending, "~"),
        (FormStatus::Valid, "+"),
        (FormStatus::Invalid, "!"),
        (FormStatus::Normal, " "),
    ] {
        let row = FormRow { status, ..base };
        let layout = ui.form_row(ui.area(), row, Theme::DUSK)?;
        assert_eq!(
            (layout.input, layout.message, layout.height),
            (initial.input, initial.message, initial.height)
        );
        let cell = ui.cell_at(7, 0).unwrap();
        assert_eq!(cell.text(), marker);
        assert_eq!(
            cell.style.attrs.contains(Attrs::REVERSE),
            status == FormStatus::Invalid
        );
    }
    Ok(())
}

#[test]
fn measurement_limits_and_combined_byte_budget_are_checked_before_drawing() -> Result<()> {
    let mut ui = Tidal::new(16, 2)?;
    let long = "海".repeat(MAX_TEXT_BYTES / 3);
    let at_limit = FormRow {
        label: "x",
        message: &long,
        ..Default::default()
    };
    layout_form_row(8192, 8192, at_limit)?;
    for (w, h) in [(8193, 0), (1, 8193), (u32::MAX, 1)] {
        assert_eq!(layout_form_row(w, h, pending()), Err(Error::InvalidForm));
    }
    ui.fill(ui.area(), '.', Style::default());
    ui.render()?;
    let over = FormRow {
        label: "é",
        ..at_limit
    };
    assert_eq!(layout_form_row(16, 2, over), Err(Error::InvalidForm));
    assert_eq!(
        ui.form_row(ui.area(), over, Theme::default()),
        Err(Error::InvalidForm)
    );
    assert!(ui.render()?.is_empty());
    Ok(())
}
