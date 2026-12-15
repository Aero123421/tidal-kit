use tidal_kit::{
    measure_hint_guide, Attrs, DesignPart, DesignState, DesignSystem, Error, GuidePosition, Hint,
    HintBarOptions, HintGuideOptions, Rect, Result, Style, StylePatch, Tidal, MAX_TEXT_BYTES,
};

#[test]
fn guide_uses_full_captions_in_a_clipped_view() -> Result<()> {
    let items = [
        Hint {
            compact: Some(""),
            ..Hint::new("F1", "Show help")
        },
        Hint::new("↑", "東京"),
    ];
    let mut ui = Tidal::new(32, 5)?;
    ui.fill(ui.area(), '.', Style::default());
    let bar = ui.hint_bar(Rect::new(0, 0, 2, 1), &items, HintBarOptions::default())?;
    assert_eq!(bar.shown, 1);
    let system = DesignSystem {
        styles: &[(
            DesignPart::Body,
            StylePatch {
                fg: Some(0x145aaa),
                add: Attrs::ITALIC,
                ..Default::default()
            },
        )],
        ..Default::default()
    };
    let opts = HintGuideOptions {
        gap: 3,
        ..Default::default()
    };
    let mut pane = ui.view(Rect::new(2, 1, 25, 3));
    let layout = pane.hint_guide(Rect::new(1, 1, u32::MAX, u32::MAX), &items, opts, &system)?;
    assert_eq!(layout, measure_hint_guide(24, 2, &items, opts, &system)?);
    assert_eq!((layout.count, layout.end, layout.label_x), (2, 2, 5));
    assert_eq!(ui.cell_at(3, 2).unwrap().text(), "F");
    let caption = ui.cell_at(3 + layout.label_x, 3).unwrap();
    assert_eq!(caption.text(), "東");
    assert_eq!(
        caption.style,
        system.style(DesignPart::Body, DesignState::default())?
    );
    assert!(ui.snapshot()?.contains("Show help"));
    for (x, y) in [(2, 2), (27, 2), (3, 1), (3, 4)] {
        assert_eq!(ui.cell_at(x, y).unwrap().text(), ".");
    }
    Ok(())
}

#[test]
fn scrolls_by_item_page_and_wrapped_line() -> Result<()> {
    let items = [Hint::new("S", "Save"); 6];
    let system = DesignSystem::default();
    let page = |first| {
        measure_hint_guide(
            24,
            2,
            &items,
            HintGuideOptions {
                first,
                ..Default::default()
            },
            &system,
        )
    };
    let home = page(GuidePosition::default())?;
    assert_eq!(home.previous, home.first);
    assert_eq!(home.page_up, home.first);
    assert_eq!((home.rows, home.total_rows), (2, 6));
    assert_eq!(page(home.next)?.previous, home.first);
    assert_eq!(home.next.item, 1);
    assert_eq!(home.page_down.item, 2);
    assert_eq!(page(home.page_down)?.page_up, home.first);
    let end = page(home.last)?;
    assert_eq!(end.end, 6);
    assert_eq!(end.next, end.first);
    assert_eq!(end.page_down, end.first);
    let stale = GuidePosition {
        item: u32::MAX,
        line: u32::MAX,
    };
    assert_eq!(page(stale)?, end);

    let tall = [Hint::new("S", "保存する前にファイル名を確認")];
    let mut ui = Tidal::new(4, 2)?;
    let mut opts = HintGuideOptions::default();
    let start = ui.hint_guide(ui.area(), &tall, opts, &system)?;
    let measured = measure_hint_guide(4, 0, &tall, opts, &system)?;
    assert_eq!((measured.rows, measured.total_rows), (0, start.total_rows));
    assert_eq!(start.label_x, 0);
    assert_eq!(start.next, GuidePosition { item: 0, line: 1 });
    assert!(start.last.line > 1);
    opts.first = start.next;
    let next = ui.hint_guide(ui.area(), &tall, opts, &system)?;
    assert_eq!(next.previous, start.first);
    assert_eq!(next, measure_hint_guide(4, 2, &tall, opts, &system)?);
    assert_eq!(
        measure_hint_guide(48, 2, &tall, opts, &system)?.first,
        start.first
    );
    Ok(())
}

#[test]
fn disabled_indices_cover_both_mask_words() -> Result<()> {
    let mut ui = Tidal::new(20, 64)?;
    let items = [Hint::new("A", "Action"); 64];
    let system = DesignSystem::default();
    let opts = HintGuideOptions {
        disabled: &[0, 31, 32, 63],
        ..Default::default()
    };
    let layout = ui.hint_guide(ui.area(), &items, opts, &system)?;
    assert_eq!(layout.end, 64);
    for y in [0, 1, 31, 32, 62, 63] {
        let state = if opts.disabled.contains(&(y as usize)) {
            DesignState::DISABLED
        } else {
            DesignState::default()
        };
        assert_eq!(
            ui.cell_at(0, y).unwrap().style,
            system.style(DesignPart::Title, state)?
        );
        assert_eq!(
            ui.cell_at(layout.label_x, y).unwrap().style,
            system.style(DesignPart::Body, DesignState::default())?
        );
    }
    Ok(())
}

#[test]
fn invalid_requests_leave_cells_untouched() -> Result<()> {
    let mut ui = Tidal::new(20, 3)?;
    ui.fill(ui.area(), '.', Style::default());
    let before = ui.snapshot()?;
    let items = [Hint::new("R", "Retry")];
    let system = DesignSystem::default();
    let base = HintGuideOptions::default();
    for opts in [
        HintGuideOptions {
            disabled: &[1],
            ..base
        },
        HintGuideOptions {
            disabled: &[usize::MAX],
            ..base
        },
        HintGuideOptions { gap: 8193, ..base },
        HintGuideOptions {
            min_label: 8193,
            ..base
        },
    ] {
        assert_eq!(
            ui.hint_guide(ui.area(), &items, opts, &system),
            Err(Error::InvalidHints)
        );
    }
    let long = "x".repeat(MAX_TEXT_BYTES);
    let over_budget = Hint {
        compact: Some(&long),
        ..items[0]
    };
    for invalid in [&[items[0]; 65][..], &[over_budget]] {
        assert_eq!(
            ui.hint_guide(ui.area(), invalid, base, &system),
            Err(Error::InvalidHints)
        );
    }
    let bad = DesignSystem {
        styles: &[(
            DesignPart::Title,
            StylePatch {
                fg: Some(u32::MAX),
                ..Default::default()
            },
        )],
        ..system
    };
    assert_eq!(
        ui.hint_guide(ui.area(), &items, base, &bad),
        Err(Error::InvalidTheme)
    );
    assert_eq!(
        measure_hint_guide(8193, 1, &items, base, &system),
        Err(Error::InvalidHints)
    );
    assert_eq!(ui.snapshot()?, before);
    Ok(())
}
