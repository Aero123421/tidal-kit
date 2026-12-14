use tidal_kit::{
    Attrs, Density, DesignPart, DesignState, DesignSystem, Rect, StylePatch, Theme, ThemePreset,
    Tidal, WorkspaceHeading, WorkspaceRow,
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
    Ok(())
}
