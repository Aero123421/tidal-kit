use tidal_kit::{
    measure_hint_guide, Attrs, Density, DesignPart, DesignState, DesignSystem, Hint,
    HintGuideOptions, Rect, StylePatch, Theme, ThemePreset, Tidal, WorkspaceHeading, WorkspaceRow,
};

fn rect(r: Rect) -> String {
    format!("{},{},{},{}", r.x, r.y, r.w, r.h)
}

fn main() -> tidal_kit::Result<()> {
    let system = DesignSystem {
        theme: Some(Theme::preset(ThemePreset::Paper)?),
        density: Density::Spacious,
        gap_cells: Some(4),
        styles: &[(
            DesignPart::Title,
            StylePatch {
                fg: Some(0x123456),
                opacity: 128,
                add: Attrs::ITALIC,
                remove: Attrs::BOLD,
                ..Default::default()
            },
        )],
        ..Default::default()
    };
    for width in [3, 96] {
        let (inset, gap) = system.spacing(width)?;
        print!("{inset},{gap}\0");
    }
    for width in [79, 80, 96] {
        let panes = system.split(Rect::new(3, 2, width, 8), Default::default())?;
        print!(
            "{},{}\0",
            rect(panes.list),
            rect(panes.detail.unwrap_or_default())
        );
    }
    let mut ui = Tidal::new(40, 6)?;
    let inside = ui.workspace_panel(Rect::new(1, 0, 38, 6), "Files", &system)?;
    print!("{}\0", rect(inside));
    let heading = WorkspaceHeading {
        title: "Docs",
        context: "src/",
        meta: "1/2",
        inset: Some(0),
    };
    ui.workspace_heading(inside, &heading, &system)?;
    let row = WorkspaceRow {
        label: "notes-東京テ\u{3099}モ-file.txt",
        meta: "4 B",
        matched: Some(9..15),
        state: DesignState::SELECTED | DesignState::FOCUSED,
        ..Default::default()
    };
    for area in [
        Rect::new(2, 2, 36, 1),
        Rect::new(2, 3, 13, 1),
        Rect::new(2, 4, 7, 1),
    ] {
        for r in [
            system.measure_row(area, &row)?,
            ui.workspace_row(area, &row, &system)?,
        ] {
            print!(
                "{},{},{},{}\0",
                rect(r.label),
                rect(r.meta),
                r.label_cells,
                u8::from(r.clipped)
            );
        }
    }
    for x in 21..=22 {
        let mut state = DesignState::PRESSED | DesignState::FOCUSED;
        if x == 22 {
            state |= DesignState::DISABLED;
        }
        ui.text(x, 4, "B", system.style(DesignPart::Button, state)?)?;
    }
    print!("{}\0", ui.snapshot_svg(Default::default())?);
    let keys = [
        Hint::new("Ctrl+S", "Review the change"),
        Hint::new("↑↓", "次の区間を見る"),
        Hint::new("Space", "Resume the current job"),
        Hint::new("?", "Show controls"),
    ];
    let mut options = HintGuideOptions {
        disabled: &[2],
        ..Default::default()
    };
    let tiny = measure_hint_guide(8, 2, &keys, options, &system)?;
    let normal = measure_hint_guide(24, 4, &keys, options, &system)?;
    options.first = normal.next;
    let shown = ui.hint_guide(Rect::new(2, 1, 24, 4), &keys, options, &system)?;
    for g in [tiny, normal, shown] {
        for p in [g.first, g.previous, g.next, g.page_up, g.page_down, g.last] {
            print!("{},{},", p.item, p.line);
        }
        print!(
            "{},{},{},{},{}\0",
            g.end, g.count, g.rows, g.total_rows, g.label_x
        );
    }
    print!("{}\0", ui.snapshot_svg(Default::default())?);

    use tidal_kit::StatusFact;
    ui.resize(84, 7)?;
    let facts = [
        StatusFact {
            short: "E 4",
            part: DesignPart::Danger,
            priority: 5,
            reserve_cells: 12,
            ..StatusFact::new("4 errors")
        },
        StatusFact {
            part: DesignPart::Title,
            priority: 6,
            trailing: true,
            ..StatusFact::new("Cafe\u{301}")
        },
        StatusFact {
            short: "W 6",
            part: DesignPart::Warning,
            priority: 5,
            ..StatusFact::new("6 alerts")
        },
        StatusFact {
            short: "1/4",
            priority: 10,
            trailing: true,
            reserve_cells: 14,
            ..StatusFact::new("位置 1/4")
        },
        StatusFact {
            priority: 5,
            ..StatusFact::new("7 skipped")
        },
    ];
    for y in [1, 6] {
        ui.workspace_status(Rect::new(1, y, 3, 1), &[StatusFact::new("###")], &system)?;
    }
    for (i, width) in [1, 20, 36, 45, 80].into_iter().enumerate() {
        let area = Rect::new(2, i as u32 + 1, width, 2);
        for slots in [
            system.measure_status(area, &facts)?,
            ui.workspace_status(area, &facts, &system)?,
        ] {
            for (j, slot) in slots.iter().enumerate() {
                if j != 0 {
                    print!(",");
                }
                print!("{},{}", rect(slot.bounds), slot.form as u8);
            }
            print!("\0");
        }
    }
    print!("{}\0", ui.snapshot_svg(Default::default())?);
    Ok(())
}
