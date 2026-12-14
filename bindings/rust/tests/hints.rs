use tidal_kit::{
    layout_hints, Align, Attrs, Error, Hint, HintLayout, HintSpan, HintStyle, Mode, Rect, Result,
    Style, Theme, Tidal, MAX_TEXT_BYTES,
};

#[test]
fn narrow_rows_choose_whole_hints_and_preserve_original_indices() -> Result<()> {
    let items = [
        Hint::new("F1", "Help"),
        Hint {
            key: "F2",
            label: "保存",
            compact: Some(""),
            priority: 1,
        },
        Hint {
            key: "Esc",
            label: "Cancel",
            compact: Some("戻"),
            priority: 2,
        },
    ];
    let style = HintStyle::default();
    assert_eq!(layout_hints(1, &items, style)?.shown, 0);
    let small = layout_hints(3, &items, style)?;
    assert_eq!(small.spans().len(), items.len());
    assert_eq!(
        small.spans()[1],
        HintSpan {
            x: 0,
            width: 2,
            compact: true
        }
    );
    assert_eq!(small.hit(1), Some(1));
    assert_eq!(small.hit(2), None);
    assert_eq!(small.hit(u32::MAX), None);

    // Six cells fit Esc and its shorter label exactly. F2 is lower priority.
    let mut ui = Tidal::new(6, 1)?;
    let short = ui.hints(ui.area(), &items, style)?;
    assert_eq!(short.hit(5), Some(2));
    assert!(short.spans()[2].compact);
    assert_eq!(ui.snapshot()?, "Esc 戻");
    ui.resize(9, 1)?;
    let both = ui.hints(ui.area(), &items, style)?;
    assert_eq!((both.shown, both.width), (2, 9));
    assert_eq!(ui.snapshot()?, "F2 Esc 戻");
    assert_eq!(
        (both.hit(0), both.hit(2), both.hit(3)),
        (Some(1), None, Some(2))
    );

    let ties = [Hint::new("海", ""), Hint::new("🌊", "")];
    assert_eq!(layout_hints(2, &ties, style)?.hit(0), Some(0));
    assert_eq!(layout_hints(1, &ties, style)?.shown, 0);
    assert_eq!(layout_hints(2, &items[..1], style)?.shown, 0); // no bare F1
    Ok(())
}

#[test]
fn press_only_changes_style_inside_a_nested_row() -> Result<()> {
    let mut ui = Tidal::new(24, 4)?;
    ui.set_mode(Mode::Mono)?;
    ui.fill(ui.area(), '.', Style::default());
    let items = [Hint::new("u", "👩‍💻"), Hint::new("Tab", "e\u{301}海")];
    let style = HintStyle {
        alignment: Align::Right,
        ..HintStyle::themed(Theme::DUSK)
    };
    let row = Rect::new(2, 1, u32::MAX, u32::MAX);
    let mut pane = ui.view(Rect::new(1, 0, 20, 3));
    let layout = pane.hints(row, &items, style)?;
    assert_eq!(layout, layout_hints(18, &items, style)?);
    assert_eq!(layout.width, 13);
    assert_eq!(layout.hit(4), None);
    assert_eq!(layout.hit(5), Some(0));
    assert_eq!(layout.hit(9), None);
    assert_eq!(layout.hit(11), Some(1));
    assert_eq!(layout.hit(17), Some(1));
    assert_eq!(pane.cell_at(9, 1).unwrap().text(), "👩‍💻");
    let held = HintStyle {
        pressed: Some(1),
        ..style
    };
    assert_eq!(pane.hints(row, &items, held)?, layout);
    let key = pane.cell_at(13, 1).unwrap().style;
    assert_eq!(key.fg, Theme::DUSK.fg);
    assert_eq!(key.attrs, Attrs::BOLD | Attrs::REVERSE | Attrs::UNDERLINE);
    let label = pane.cell_at(17, 1).unwrap();
    assert_eq!(label.text(), "e\u{301}");
    assert_eq!(label.style.fg, Theme::DUSK.muted);
    assert_eq!(label.style.attrs, Attrs::REVERSE | Attrs::UNDERLINE);
    assert_eq!(pane.cell_at(19, 1).unwrap().style, label.style);
    assert_eq!(pane.cell_at(1, 1).unwrap().text(), ".");
    assert_eq!(pane.cell_at(2, 2).unwrap().text(), ".");
    assert_eq!(ui.cell_at(21, 1).unwrap().text(), ".");
    assert_eq!(ui.hints(Rect::new(3, 1, 18, 1), &items, style)?, layout);
    assert_eq!(ui.cell_at(15, 1).unwrap().style, style.key);
    Ok(())
}

#[test]
fn layout_limits_and_empty_rows_leave_no_stale_targets() -> Result<()> {
    let mut ui = Tidal::new(20, 2)?;
    let style = HintStyle::default();
    let items = [Hint::new("k", "Key"); HintLayout::MAX_ITEMS + 1];
    let max = layout_hints(8192, &items[..64], style)?;
    assert_eq!(max.shown, 64);
    assert_eq!(layout_hints(8193, &[], style), Err(Error::InvalidHints));
    ui.fill(ui.area(), '.', Style::default());
    ui.render()?;
    let mut draw = |h: &[Hint<'_>], s| ui.hints(Rect::new(0, 0, 20, 1), h, s);
    assert_eq!(draw(&items, style), Err(Error::InvalidHints));
    let long = "x".repeat(MAX_TEXT_BYTES / 2);
    assert_eq!(
        draw(&[Hint::new("a", &long), Hint::new("b", &long)], style),
        Err(Error::InvalidHints)
    );
    for pressed in [Some(1), Some(usize::MAX)] {
        assert_eq!(
            draw(&items[..1], HintStyle { pressed, ..style }),
            Err(Error::InvalidHints)
        );
    }
    assert_eq!(
        draw(
            &items[..1],
            HintStyle {
                label: Style::new(0, 0x1000000),
                ..style
            }
        ),
        Err(Error::InvalidHints)
    );
    let empty = ui.hints(Rect::new(0, 2, 20, 1), &items[..1], style)?;
    assert_eq!(empty, layout_hints(0, &items[..1], style)?);
    assert_eq!((empty.width, empty.shown, empty.hit(0)), (0, 0, None));
    assert!(ui.render()?.is_empty());
    assert_eq!(ui.hints(ui.area(), &[], style)?, HintLayout::default());
    assert_eq!(ui.snapshot()?, "                    \n....................");
    Ok(())
}
