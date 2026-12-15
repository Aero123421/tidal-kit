use tidal_kit::{
    Attrs, Density, DesignPart, DesignState, DesignSystem, Error, Rect, Result, StatusFact,
    StatusForm, StatusSlot, Style, StylePatch, Theme, ThemePreset, Tidal, WorkspaceHeading,
    WorkspaceOptions, WorkspaceRow, MAX_TEXT_BYTES,
};

#[test]
fn status_preserves_both_edges_priorities_and_unicode_cell_bounds() -> Result<()> {
    use StatusForm::{Full, Hidden, Short};
    let sys = DesignSystem {
        gap_cells: Some(2),
        inset_cells: Some(4),
        ..Default::default()
    };
    let facts = [
        StatusFact {
            short: "東",
            reserve_cells: 6,
            ..StatusFact::new("東京")
        },
        StatusFact {
            short: "OK",
            priority: 2,
            part: DesignPart::Success,
            trailing: true,
            ..StatusFact::new("Ready")
        },
        StatusFact {
            priority: 1,
            reserve_cells: 4,
            ..StatusFact::new("5")
        },
        StatusFact {
            trailing: true,
            reserve_cells: 3,
            ..StatusFact::new("Z")
        },
    ];
    let mut ui = Tidal::new(24, 3)?;
    ui.fill(ui.area(), '.', Style::default());
    let slot = |x, w, form| StatusSlot {
        bounds: Rect::new(x, 1, w, 1),
        form,
    };
    let hidden = StatusSlot {
        bounds: Rect::default(),
        form: Hidden,
    };
    for (width, expected) in [
        (
            22,
            [
                slot(2, 4, Full),
                slot(15, 5, Full),
                slot(9, 1, Full),
                slot(23, 1, Full),
            ],
        ),
        // Reservations drop together, before any phrase is shortened.
        (
            20,
            [
                slot(2, 4, Full),
                slot(14, 5, Full),
                slot(8, 1, Full),
                slot(21, 1, Full),
            ],
        ),
        (
            8,
            [
                slot(2, 2, Short),
                slot(8, 2, Short),
                slot(5, 1, Full),
                hidden,
            ],
        ),
        (4, [hidden, slot(4, 2, Short), slot(2, 1, Full), hidden]),
        (0, [hidden; 4]),
    ] {
        let area = Rect::new(2, 1, width, 2);
        assert_eq!(sys.measure_status(area, &facts)?, expected);
        assert_eq!(ui.workspace_status(area, &facts, &sys)?, expected);
    }
    let clipped = ui.workspace_status(Rect::new(2, 1, 80, 2), &facts, &sys)?;
    assert_eq!(clipped, sys.measure_status(Rect::new(2, 1, 22, 2), &facts)?);
    assert_eq!(ui.cell_at(2, 1).unwrap().text(), "東");
    for (x, part) in [
        (2, DesignPart::Secondary),
        (7, DesignPart::Body),
        (15, DesignPart::Success),
    ] {
        assert_eq!(
            ui.cell_at(x, 1).unwrap().style,
            sys.style(part, DesignState::default())?
        );
    }
    assert!(ui
        .workspace_status(Rect::new(2, 1, 22, 2), &[], &sys)?
        .is_empty());
    assert_eq!(
        ui.snapshot()?,
        format!("{0}\n..{1}\n{0}", ".".repeat(24), " ".repeat(22))
    );
    Ok(())
}

#[test]
fn status_validates_hidden_facts_before_clearing() -> Result<()> {
    let sys = DesignSystem::default();
    let mut ui = Tidal::new(1, 1)?;
    ui.fill(ui.area(), '#', Style::default());
    let fact = StatusFact::new("x");
    let mut facts = [fact; 65];
    assert_eq!(sys.measure_status(ui.area(), &facts[..64])?.len(), 64);
    assert_eq!(
        ui.workspace_status(ui.area(), &facts, &sys),
        Err(Error::InvalidLayout)
    );
    for bad in ["", " ", "\u{200b}", "a\n", "a\0b", "\u{2028}"] {
        facts[63] = StatusFact::new(bad);
        assert_eq!(
            ui.workspace_status(ui.area(), &facts[..64], &sys),
            Err(Error::InvalidLayout)
        );
    }
    for bad in [
        StatusFact {
            short: "a\tb",
            ..fact
        },
        StatusFact {
            reserve_cells: 8193,
            ..fact
        },
    ] {
        assert_eq!(
            ui.workspace_status(ui.area(), &[bad], &sys),
            Err(Error::InvalidLayout)
        );
    }
    let long = "x".repeat(MAX_TEXT_BYTES);
    let large = StatusFact::new(&long);
    assert!(sys.measure_status(ui.area(), &[large]).is_ok());
    assert_eq!(
        ui.workspace_status(ui.area(), &[fact, large], &sys),
        Err(Error::TextTooLong)
    );
    assert_eq!(ui.snapshot()?, "#");
    Ok(())
}

#[test]
fn system_resolves_named_overrides_after_state() -> Result<()> {
    let idle = DesignState::default();
    let active = DesignState::SELECTED | DesignState::FOCUSED;
    let base = DesignSystem::default();
    let harbor = Theme::preset(ThemePreset::Harbor)?;
    assert_eq!(
        base.style(DesignPart::Body, idle)?,
        Style::new(harbor.fg, harbor.bg)
    );
    assert!(base
        .style(DesignPart::Marker, active)?
        .attrs
        .contains(Attrs::REVERSE));
    assert!(!base
        .style(DesignPart::Row, active)?
        .attrs
        .contains(Attrs::REVERSE));

    let paper = Theme::preset(ThemePreset::Paper)?;
    let styles = [(
        DesignPart::Title,
        StylePatch {
            fg: Some(0x704010),
            remove: Attrs::BOLD | Attrs::UNDERLINE,
            add: Attrs::BOLD | Attrs::ITALIC,
            ..Default::default()
        },
    )];
    let custom = DesignSystem {
        theme: Some(paper),
        styles: &styles,
        ..base
    };
    assert_eq!(
        custom.style(DesignPart::Title, active)?,
        Style::new(0x704010, paper.selected).with(Attrs::BOLD | Attrs::ITALIC)
    );
    assert_eq!(custom.style(DesignPart::Body, active)?.fg, paper.accent);
    assert_eq!(base.style(DesignPart::Title, active)?.fg, harbor.accent);
    Ok(())
}

#[test]
fn pane_bounds_use_absolute_cells_and_respect_density() -> Result<()> {
    let system = DesignSystem::default();
    for (density, expected) in [
        (Density::Regular, (1, 2)),
        (Density::Compact, (0, 1)),
        (Density::Spacious, (2, 3)),
    ] {
        assert_eq!(DesignSystem { density, ..system }.spacing(80)?, expected);
    }
    let custom = DesignSystem {
        inset_cells: Some(0),
        gap_cells: Some(5),
        ..system
    };
    assert_eq!(custom.spacing(80)?, (0, 5));
    assert_eq!(custom.spacing(3)?, (0, 1));
    let area = Rect::new(3, 2, 80, 8);
    let panes = system.split(area, Default::default())?;
    assert_eq!(panes.list, Rect::new(3, 2, 32, 8));
    assert_eq!(panes.detail, Some(Rect::new(37, 2, 46, 8)));
    let small = Rect { w: 79, ..area };
    assert_eq!(system.split(small, Default::default())?.detail, None);
    let detail = system.split(
        small,
        WorkspaceOptions {
            detail_only: true,
            ..Default::default()
        },
    )?;
    assert_eq!(detail.list.w, 0);
    assert_eq!(detail.detail, Some(small));
    assert!(system.spacing(8193).is_err());
    assert!(system
        .split(Rect::new(8192, 0, 1, 1), Default::default())
        .is_err());
    assert!(system
        .split(
            area,
            WorkspaceOptions {
                percent: 101,
                ..Default::default()
            }
        )
        .is_err());
    Ok(())
}

#[test]
fn drawing_and_measurement_share_absolute_unicode_bounds() -> Result<()> {
    let mut ui = Tidal::new(36, 8)?;
    ui.fill(ui.area(), '.', Style::default());
    let sys = DesignSystem::default();
    let inner = ui.workspace_panel(Rect::new(2, 1, 32, 6), "Files", &sys)?;
    assert_eq!(inner, Rect::new(3, 2, 30, 4));
    let heading = WorkspaceHeading {
        context: "src/",
        title: "東京",
        meta: "1/2",
        inset: Some(0),
    };
    ui.workspace_heading(inner, &heading, &sys)?;
    assert_eq!(ui.cell_at(3, 2).unwrap().text(), "s");
    assert_eq!(ui.cell_at(7, 2).unwrap().text(), "東");
    let row = WorkspaceRow {
        label: "a海.txt",
        meta: "1 B",
        matched: tidal_kit::find("a海.txt", "海")?,
        state: DesignState::FOCUSED | DesignState::SELECTED,
        ..Default::default()
    };
    let area = Rect::new(3, 3, 30, 2);
    let layout = sys.measure_row(area, &row)?;
    assert_eq!(layout.label, Rect::new(4, 3, 23, 1));
    assert_eq!(layout.meta, Rect::new(29, 3, 3, 1));
    assert_eq!(layout.label_cells, 7);
    assert!(!layout.clipped);
    assert_eq!(ui.workspace_row(area, &row, &sys)?, layout);
    assert_eq!(ui.cell_at(5, 3).unwrap().text(), "海");
    assert_eq!(
        ui.cell_at(5, 3).unwrap().style,
        sys.style(DesignPart::Match, row.state)?
    );
    assert_eq!(ui.cell_at(1, 3).unwrap().text(), ".");
    let narrow = Rect::new(3, 4, 7, 1);
    let clipped = sys.measure_row(narrow, &row)?;
    assert!(clipped.clipped);
    assert_eq!(clipped.meta.w, 0);
    assert_eq!(ui.workspace_row(narrow, &row, &sys)?, clipped);
    Ok(())
}

#[test]
fn invalid_requests_leave_the_surface_intact() -> Result<()> {
    let mut ui = Tidal::new(32, 4)?;
    let area = ui.area();
    ui.fill(area, '.', Style::default());
    let before = ui.snapshot()?;
    let base = DesignSystem::default();
    let patch = (DesignPart::Body, StylePatch::default());
    for styles in [
        &[patch, patch][..],
        &[patch; 18],
        &[(
            DesignPart::Accent,
            StylePatch {
                bg: Some(u32::MAX),
                ..Default::default()
            },
        )],
    ] {
        let sys = DesignSystem { styles, ..base };
        assert!(ui.workspace_panel(area, "test", &sys).is_err());
    }
    let long = "x".repeat(MAX_TEXT_BYTES);
    let heading = WorkspaceHeading {
        title: &long,
        meta: "!",
        ..Default::default()
    };
    assert_eq!(
        ui.workspace_heading(area, &heading, &base),
        Err(Error::TextTooLong)
    );
    assert!(ui.workspace_panel(area, "two\nlines", &base).is_err());
    let mut row = WorkspaceRow {
        label: "海",
        ..Default::default()
    };
    for range in [1..3, 0..4, 1..1, 0..usize::MAX] {
        row.matched = Some(range);
        assert!(ui.workspace_row(area, &row, &base).is_err());
    }
    row.matched = tidal_kit::find(row.label, "")?;
    assert_eq!(base.measure_row(area, &row)?.label_cells, 2);
    row.meta = "\r";
    assert!(ui.workspace_row(area, &row, &base).is_err());
    assert_eq!(ui.snapshot()?, before);
    Ok(())
}

#[test]
fn focus_changes_the_ink_but_keeps_the_matched_text_in_place() -> Result<()> {
    let mut ui = Tidal::new(4, 1)?;
    let system = DesignSystem {
        density: Density::Compact,
        ..Default::default()
    };
    let mut row = WorkspaceRow {
        label: "東京",
        matched: tidal_kit::find("東京", "東京")?,
        state: DesignState::SELECTED,
        ..Default::default()
    };
    let layout = ui.workspace_row(ui.area(), &row, &system)?;
    let inactive = ui.cell_at(0, 0).unwrap().style;
    row.state = row.state | DesignState::FOCUSED;
    assert_eq!(ui.workspace_row(ui.area(), &row, &system)?, layout);
    let focused = ui.cell_at(0, 0).unwrap().style;
    assert!(inactive.attrs.contains(Attrs::REVERSE));
    assert!(!inactive.attrs.contains(Attrs::UNDERLINE));
    assert!(focused.attrs.contains(Attrs::UNDERLINE | Attrs::REVERSE));
    Ok(())
}
