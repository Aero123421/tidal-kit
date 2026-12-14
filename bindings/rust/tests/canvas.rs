use tidal_kit::{
    ansi_width, wrapped_height, Align, AnsiOptions, Attrs, ButtonState, Canvas, Document,
    DocumentSpan, Error, Rect, Result, Style, StylePatch, Theme, Tidal,
    Track::{Fixed, Flex},
    VirtualList, Wrap, MAX_TEXT_BYTES,
};

const BIG: u32 = u32::MAX;
const ALL: Rect = Rect::new(0, 0, BIG, BIG);

#[test]
fn a_list_row_cannot_overwrite_the_detail_pane() -> Result<()> {
    let mut ui = Tidal::new(12, 2)?;
    let [list, preview] = ui.columns(ui.area(), 0, [Fixed(4), Flex(1)])?;
    ui.label(preview, "Preview", Align::Left, Theme::default())?;
    VirtualList::new(1).draw(&mut ui, list, |ui, row, _, _| {
        let mut pane = ui.view(row);
        assert_eq!(pane.text(0, 0, "Ready 🌊", Style::default())?, 4);
        assert_eq!(pane.text(0, 1, "hidden", Style::default())?, 0);
        assert_eq!(pane.cell_at(4, 0), None);
        Ok(())
    })?;
    assert_eq!(ui.snapshot()?, "ReadPreview \n            ");
    // The original full-screen API has no residual clip.
    assert_eq!(ui.text(0, 1, "Ready 🌊", Style::default())?, 8);
    Ok(())
}

#[test]
fn nested_controls_match_direct_drawing_at_absolute_coordinates() -> Result<()> {
    let mut ui = Tidal::new(15, 9)?;
    let mut direct = Tidal::new(15, 9)?;
    let t = Theme::HIGH_CONTRAST_DARK;
    let s = Style::new(t.accent, t.bg);
    ui.fill(ALL, '.', s);
    direct.fill(ALL, '.', s);
    let mut panel = ui.view(Rect::new(2, 0, 12, 10)).inset(1, 1);
    assert_eq!(panel.bounds(), Rect::new(3, 1, 10, 7));
    let mut body = panel.view(Rect::new(2, 1, BIG, BIG));
    assert_eq!(body.bounds(), Rect::new(5, 2, 8, 6));
    assert_eq!(body.area(), Rect::new(0, 0, 8, 6));
    body.fill(ALL, ' ', s);
    direct.fill(body.bounds(), ' ', s);
    let row = |y| Rect::new(0, y, BIG, 1);
    let abs = |y: u32| Rect::new(5, y + 2, 8, 1);
    body.label(row(0), "Job queue", Align::Left, t)?;
    direct.label(abs(0), "Job queue", Align::Left, t)?;
    body.label_style(row(1), "海", Align::Right, s)?;
    direct.label_style(abs(1), "海", Align::Right, s)?;
    body.button(row(2), "Save", true, t)?;
    direct.button(abs(2), "Save", true, t)?;
    body.button_state(row(3), "Cancel", ButtonState::Pressed, t)?;
    direct.button_state(abs(3), "Cancel", ButtonState::Pressed, t)?;
    body.checkbox(row(4), "Notify", true, ButtonState::Normal, t)?;
    direct.checkbox(abs(4), "Notify", true, ButtonState::Normal, t)?;
    body.progress(1, 5, BIG, 0.5, s);
    direct.progress(6, 7, 7, 0.5, s);
    assert_eq!(body.cell_at(6, 1).unwrap().text(), "海");
    assert_eq!(body.cell_at(7, 1).unwrap().width, 0);
    panel.text(0, 0, "Top", s)?;
    direct.text(3, 1, "Top", s)?;
    assert_eq!(ui.render()?, direct.render()?);
    Ok(())
}

#[test]
fn empty_and_saturating_geometry_keeps_the_clip_and_validation() -> Result<()> {
    let r = Rect::new(3, 4, 5, 3);
    assert_eq!(r.inset(BIG, BIG), Rect::new(8, 7, 0, 0));
    let huge = Rect::new(BIG - 1, BIG - 2, BIG, BIG);
    assert_eq!(huge.intersection(ALL), Rect::new(BIG - 1, BIG - 2, 1, 2));
    assert_eq!(huge.intersection(r), r.intersection(huge));
    assert!(huge.inset(BIG, BIG).is_empty());
    let mut ui = Tidal::new(12, 9)?;
    let s = Style::default();
    ui.fill(ALL, '.', s);
    ui.render()?;
    let mut panel = ui.view(r);
    let too_long = "x".repeat(MAX_TEXT_BYTES + 1);
    for area in [Rect::new(0, 0, 0, 1), Rect::new(0, 3, 5, BIG), huge] {
        let mut child = panel.view(area);
        assert!(child.area().is_empty());
        assert_eq!(child.cell_at(0, 0), None);
        assert_eq!(child.text(0, 0, "a", s)?, 0);
        assert_eq!(child.text(0, 0, &too_long, s), Err(Error::TextTooLong));
        assert_eq!(
            child.ansi_line(0, 0, BIG, &too_long, AnsiOptions::default()),
            Err(Error::TextTooLong)
        );
        assert_eq!(
            child.wrapped_text(ALL, &too_long, 0, Wrap::Word, s),
            Err(Error::TextTooLong)
        );
        assert_eq!(child.paragraph(ALL, "!", Theme::default())?, 0);
        assert_eq!(child.markdown(ALL, "!", 0, Theme::default())?, 0);
        child.progress(0, 0, BIG, 1., s);
        child.fill(ALL, '#', s);
        child.button(ALL, "hidden", true, Theme::default())?;
        child.restyle(
            ALL,
            StylePatch {
                add: Attrs::BOLD,
                ..Default::default()
            },
        )?;
    }
    assert_eq!(panel.cell_at(BIG, BIG), None);
    assert_eq!(panel.text(BIG, 0, "x", s)?, 0);
    panel.progress(0, BIG, BIG, 1., s);
    assert!(ui.render()?.is_empty());
    Ok(())
}

#[test]
fn wide_text_fits_atomically_and_replaces_existing_glyphs_safely() -> Result<()> {
    let mut ui = Tidal::new(10, 1)?;
    let s = Style::new(1, 2);
    ui.text(0, 0, "A海...海.B", s)?;
    let mut row = ui.view(Rect::new(2, 0, 5, 1));
    assert_eq!(row.text_clipped(0, 0, 1, "👩‍💻", s)?, 0);
    assert_eq!(row.text(4, 0, "🌊", s)?, 0);
    assert_eq!(row.cell_at(0, 0).unwrap().width, 0);
    row.fill(ALL, '海', Style::default());
    assert_eq!(ui.cell_at(1, 0).unwrap().style, s);
    assert_eq!(ui.cell_at(7, 0).unwrap().style, s);
    assert_eq!(ui.snapshot()?, "A 海海  .B");
    Ok(())
}

#[test]
fn overlay_skips_split_glyphs_and_preserves_cursor_and_text() -> Result<()> {
    fn highlight(mut row: Canvas<'_>) -> Result<()> {
        row.restyle(
            ALL,
            StylePatch {
                bg: Some(0xffffff),
                opacity: 128,
                remove: Attrs::BOLD | Attrs::DIM,
                add: Attrs::BOLD | Attrs::UNDERLINE,
                ..Default::default()
            },
        )
    }

    let mut ui = Tidal::new(8, 1)?;
    let base = Style::new(0x123456, 0).with(Attrs::DIM | Attrs::ITALIC);
    ui.text(0, 0, "海e\u{301}🌊x海", base)?;
    ui.set_text_cursor(Some((3, 0)))?;
    let text = ui.snapshot()?;
    ui.render()?;
    highlight(ui.view(Rect::new(1, 0, 6, 1)))?;
    let tinted = Style::new(base.fg, 0x808080).with(Attrs::BOLD | Attrs::ITALIC | Attrs::UNDERLINE);
    for x in 0..8 {
        let expected = if (2..6).contains(&x) { tinted } else { base };
        assert_eq!(ui.cell_at(x, 0).unwrap().style, expected);
    }
    assert_eq!(ui.snapshot()?, text);
    assert_eq!(ui.text_cursor(), Some((3, 0)));
    assert!(!ui.render()?.is_empty());
    let patch = StylePatch {
        fg: Some(0xabcdef),
        ..Default::default()
    };
    ui.restyle(ALL, patch)?;
    assert_eq!(ui.cell_at(4, 0).unwrap().style.fg, 0xabcdef);
    ui.render()?;
    ui.restyle(ALL, patch)?;
    ui.restyle(ALL, StylePatch::default())?;
    for c in [0x1000000, BIG] {
        let bad = StylePatch {
            bg: Some(c),
            ..patch
        };
        assert_eq!(ui.restyle(ALL, bad), Err(Error::Render));
    }
    assert!(ui.render()?.is_empty());
    ui.restyle(
        ALL,
        StylePatch {
            opacity: 0,
            fg: Some(0),
            add: Attrs::REVERSE,
            ..Default::default()
        },
    )?;
    let cell = ui.cell_at(3, 0).unwrap();
    assert_eq!(cell.style.fg, 0xabcdef);
    assert!(cell.style.attrs.contains(Attrs::REVERSE));
    Ok(())
}

#[test]
fn nested_text_uses_the_measured_width_and_clips_each_row() -> Result<()> {
    let mut ui = Tidal::new(10, 8)?;
    let base = Style::default();
    ui.fill(ALL, '#', base);
    let mut parent = ui.view(Rect::new(1, 1, 7, 6));
    let mut pane = parent.view(Rect::new(1, 0, BIG, BIG));
    let text = "海「空」へ";
    let theme = Theme::default();
    assert_eq!(wrapped_height(text, pane.area().w, None, Wrap::Prose)?, 3);
    assert_eq!(
        pane.wrapped_text(Rect::new(0, 0, BIG, 2), text, 1, Wrap::Prose, base)?,
        2
    );
    assert_eq!(
        pane.paragraph(Rect::new(0, 2, BIG, 1), "ok\nhide", theme)?,
        1
    );
    assert_eq!(
        pane.markdown(Rect::new(0, 3, BIG, 2), "skip\nshow", 1, theme)?,
        1
    );

    let line = "\x1b[1m海\tA海X";
    let opts = AnsiOptions {
        scroll: 1,
        ..Default::default()
    };
    assert_eq!(ansi_width(line, opts.tab_stop)?, 8);
    assert_eq!(pane.ansi_line(0, 5, BIG, line.as_bytes(), opts)?, 6);
    assert!(pane
        .cell_at(0, 5)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::BOLD));
    assert_eq!(pane.ansi_line(0, 6, BIG, line, opts)?, 0);
    assert_eq!(ui.snapshot()?, "##########\n##「空」##\n##へ######\n##ok######\n##show  ##\n##      ##\n##   A海##\n##########");
    Ok(())
}

#[test]
fn document_clip_skips_a_split_link_and_reflow_keeps_its_tag() -> Result<()> {
    let mut ui = Tidal::new(10, 4)?;
    let base = Style::default();
    ui.fill(ALL, '#', base);
    let mut doc = Document::new("intro\nA海B空\nXYZ", 6, Wrap::Glyph)?;
    let link = DocumentSpan::new(11..14, base.with(Attrs::UNDERLINE)).with_tag(7);
    doc.set_spans(&[link])?;
    let mark = Style::new(0xffffff, 0x123456);
    let highlight = Some(DocumentSpan::new(11..14, mark));
    let outer = Rect::new(1, 1, 6, 2);
    let local = Rect::new(1, 0, BIG, BIG);
    let first = 1;
    assert_eq!(
        ui.view(outer)
            .draw_document(local, &doc, first, base, highlight)?,
        2
    );
    assert_eq!(
        ui.snapshot()?,
        "##########\n##A海B####\n##XYZ#####\n##########"
    );
    let mut pane = ui.view(outer);
    let bounds = pane.view(local).bounds();
    pane.fill(local, '#', base);
    doc.reflow(bounds.w, Wrap::Glyph)?;
    assert_eq!(pane.draw_document(local, &doc, first, base, highlight)?, 2);
    let bad = DocumentSpan::new(0..8, base);
    assert_eq!(
        pane.draw_document(local, &doc, first, base, Some(bad)),
        Err(Error::InvalidDocument)
    );
    assert_eq!(
        ui.snapshot()?,
        "##########\n##A海B####\n##空######\n##########"
    );
    for (x, y) in [(2, 2), (3, 2)] {
        assert_eq!(ui.cell_at(x, y).unwrap().style, mark);
        let hit = doc.hit(x - bounds.x, first + (y - bounds.y))?.unwrap();
        assert_eq!(hit.tag, 7);
        assert_eq!(&doc.text()[hit.range()], "空");
    }
    Ok(())
}
