use tidal_kit::{
    Attrs, ButtonState, ImageOptions, LayerOptions, Rect, Result, Style, Theme, Tidal,
};

const ALL: Rect = Rect::new(0, 0, u32::MAX, u32::MAX);

#[test]
fn nested_capture_outlives_resize_and_source_screen() -> Result<()> {
    let theme = Theme::HIGH_CONTRAST_LIGHT;
    let layer = {
        let mut src = Tidal::new(14, 5)?;
        let mut panel = src.view(Rect::new(1, 1, 10, 2));
        let area = Rect::new(2, 1, u32::MAX, u32::MAX);
        panel.button_state(area, "保存", ButtonState::Pressed, theme)?;
        let layer = panel.capture_layer(area)?;
        src.resize(1, 1)?;
        src.clear(0xff0000);
        layer
    };
    assert_eq!(layer.bounds(), Rect::new(3, 2, 8, 1));
    assert_eq!((layer.width(), layer.height()), (8, 1));

    let mut ui = Tidal::new(14, 3)?;
    ui.fill(ALL, '.', Style::default());
    ui.set_text_cursor(Some((4, 1)))?;
    let mut pane = ui.view(Rect::new(1, 1, 10, 1));
    pane.draw_layer(Rect::new(2, 0, 20, 2), &layer, Default::default())?;
    let key = pane.cell_at(4, 0).unwrap();
    assert_eq!(key.text(), "保");
    assert_eq!(key.style.fg, theme.accent);
    assert!(key
        .style
        .attrs
        .contains(Attrs::BOLD | Attrs::REVERSE | Attrs::UNDERLINE));
    assert_eq!(ui.snapshot()?.lines().nth(1), Some("...  保存  ..."));
    assert_eq!(ui.text_cursor(), Some((4, 1)));
    ui.render()?;
    ui.draw_layer(Rect::new(3, 1, 8, 1), &layer, Default::default())?;
    assert!(ui.render()?.is_empty());
    Ok(())
}

#[test]
fn clipped_source_halves_are_skipped_at_capture_and_replay() -> Result<()> {
    let mut ui = Tidal::new(6, 2)?;
    ui.text(0, 0, "海A🌊B", Style::default())?;
    let crop = ui.capture_layer(Rect::new(1, 0, 3, 1))?;
    let whole = ui.capture_layer(ALL)?;
    ui.fill(ALL, '.', Style::default());
    ui.draw_layer(ALL, &crop, Default::default())?;
    ui.draw_layer(
        Rect::new(1, 1, 3, 1),
        &whole,
        LayerOptions {
            source_x: 1,
            ..Default::default()
        },
    )?;
    assert_eq!(ui.snapshot()?, ".A....\n..A...");
    ui.draw_layer(
        Rect::new(1, 1, 4, 1),
        &whole,
        LayerOptions {
            source_x: 1,
            ..Default::default()
        },
    )?;
    assert_eq!(ui.snapshot()?, ".A....\n..A🌊.");
    Ok(())
}

#[test]
fn overwriting_halves_repairs_existing_glyphs_in_their_own_style() -> Result<()> {
    let mut ui = Tidal::new(5, 1)?;
    ui.text(0, 0, "abc", Style::default())?;
    let layer = ui.capture_layer(ALL)?;
    let old = Style::new(0x123456, 0xffcc00);
    ui.text(0, 0, "海.🌊", old)?;
    ui.render()?;
    ui.draw_layer(Rect::new(1, 0, 3, 1), &layer, Default::default())?;
    assert_eq!(ui.snapshot()?, " abc ");
    for x in [0, 4] {
        let repaired = ui.cell_at(x, 0).unwrap();
        assert_eq!(repaired.width, 1);
        assert_eq!(repaired.style, old);
    }
    assert!(!ui.render()?.is_empty());
    Ok(())
}

#[test]
fn transparency_skips_only_uncombined_spaces_even_with_a_background() -> Result<()> {
    let mut ui = Tidal::new(5, 2)?;
    let style = Style::new(0x222222, 0xabcdef);
    ui.text(0, 1, " A \u{301} B", style)?;
    let layer = ui.capture_layer(ALL)?;
    ui.fill(ALL, '.', Style::default());
    ui.draw_layer(
        ALL,
        &layer,
        LayerOptions {
            source_y: 1,
            skip_spaces: true,
            ..Default::default()
        },
    )?;
    assert_eq!(ui.snapshot()?, ".A \u{301}.B\n.....");
    assert_eq!(ui.cell_at(2, 0).unwrap().style, style);
    ui.draw_layer(ALL, &layer, Default::default())?;
    assert_eq!(ui.cell_at(0, 1).unwrap().style, style);
    Ok(())
}

#[test]
fn empty_layers_and_out_of_range_sources_are_no_ops() -> Result<()> {
    let mut ui = Tidal::new(4, 2)?;
    ui.fill(ALL, '.', Style::default());
    ui.render()?;
    for area in [Rect::new(4, 0, 1, 2), Rect::new(0, u32::MAX, 2, 1)] {
        let layer = ui.capture_layer(area)?;
        assert!(layer.is_empty());
        assert_eq!(layer.bounds(), ui.area().intersection(area));
        ui.draw_layer(ALL, &layer, Default::default())?;
    }
    let layer = ui.capture_layer(ALL)?;
    ui.draw_layer(
        ALL,
        &layer,
        LayerOptions {
            source_x: u32::MAX,
            source_y: u32::MAX,
            skip_spaces: true,
        },
    )?;
    assert!(ui.render()?.is_empty());
    Ok(())
}

#[test]
fn retained_quadrants_match_fresh_output_and_idle_diff() -> Result<()> {
    let mut ui = Tidal::new(96, 28)?;
    let pane = Rect::new(2, 1, 92, 26);
    let mut rgb = vec![0; 3 * 1024 * 1024];
    for (y, row) in rgb.chunks_exact_mut(3 * 1024).enumerate() {
        row.fill((y / 4) as u8);
    }
    ui.clear(0);
    ui.draw_rgb(pane, &rgb, 1024, 1024, ImageOptions::default())?;
    let layer = ui.capture_layer(pane)?;
    drop(rgb);
    let original = ui.snapshot()?;
    let mut other = Tidal::new(96, 28)?;
    other.clear(0);
    other.draw_layer(pane, &layer, Default::default())?;
    assert_eq!(other.snapshot()?, original);
    assert_eq!(other.render()?, ui.render()?);
    ui.clear(0);
    ui.draw_layer(pane, &layer, Default::default())?;
    assert!(ui.render()?.is_empty());
    Ok(())
}
