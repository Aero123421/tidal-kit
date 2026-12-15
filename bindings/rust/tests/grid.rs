use tidal_kit::{
    Align, Attrs, Button, DataGrid, Error, Event, GridEffect, GridOptions, GridOrder, GridSort,
    Key, Mode, Modifiers, MouseKind, Rect, Result, Style, Tidal,
};

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Modifiers::default(),
    }
}

fn mouse(kind: MouseKind, x: u32, y: u32) -> Event {
    Event::Mouse {
        button: Button::Left,
        kind,
        x,
        y,
        mods: Modifiers::default(),
    }
}

#[test]
fn dimensions_and_empty_state_are_explicit() -> Result<()> {
    for widths in [&[][..], &[0], &[8193], &[1; 257]] {
        assert!(matches!(
            DataGrid::new(1, widths, 0),
            Err(Error::InvalidGrid)
        ));
    }
    assert!(DataGrid::new(1, &[1], 2).is_err());
    let mut grid = DataGrid::new(0, &[1, 8192], 2)?;
    #[cfg(target_pointer_width = "64")]
    assert_eq!(grid.set_rows(usize::MAX), Err(Error::InvalidGrid));
    assert_eq!(grid.select(0, 0, false), Err(Error::InvalidGrid));
    assert_eq!(grid.freeze(3), Err(Error::InvalidGrid));
    assert_eq!(grid.width(2), None);
    for (column, width) in [(2, 10), (1, 0), (0, 8193)] {
        assert_eq!(grid.set_width(column, width), Err(Error::InvalidGrid));
    }
    grid.freeze(1)?;
    grid.set_width(1, 7)?;
    assert_eq!(grid.width(1), Some(7));
    assert_eq!(grid.handle(key(Key::Right))?, GridEffect::Changed);
    let state = grid.state()?;
    assert_eq!((state.rows, state.columns, state.frozen), (0, 2, 1));
    assert_eq!((state.row, state.column), (None, 1));
    assert_eq!((state.selected_rows, state.selected_columns), (0..0, 0..0));

    let mut ui = Tidal::new(12, 1)?;
    let area = ui.area();
    let frame = grid.draw(
        &mut ui,
        area,
        &["A", "B"],
        Default::default(),
        |_, _| -> Result<&str> { panic!("no body rows") },
    )?;
    assert_eq!(frame.header.h, 1);
    assert!(frame.rows.is_empty());
    grid.set_rows(u32::MAX as usize)?;
    grid.handle(key(Key::End))?;
    let state = grid.state()?;
    assert_eq!(state.row, Some(u32::MAX as usize - 1));
    let end = u32::MAX as usize;
    assert_eq!(state.selected_rows.end, end);
    let frame = grid.draw(&mut ui, area, &["A", "B"], Default::default(), |row, _| {
        assert_eq!(row, end - 1);
        Ok("last")
    })?;
    assert_eq!(frame.rows, end - 1..end);
    let last = frame.cell(end - 1, 1).unwrap();
    grid.handle(mouse(MouseKind::Press, last.x, last.y))?;
    grid.handle(mouse(MouseKind::Release, last.x, last.y))?;
    assert_eq!(
        grid.handle(key(Key::Enter))?,
        GridEffect::Activate {
            row: end - 1,
            column: 1
        }
    );
    Ok(())
}

#[test]
fn only_visible_labels_are_requested_even_at_the_last_row() -> Result<()> {
    let mut grid = DataGrid::new(1_000_000, &[8, 12, 16, 10], 1)?;
    let mut ui = Tidal::new(80, 5)?;
    ui.set_mode(Mode::Mono)?;
    let area = ui.area();
    let headers = ["Job", "Owner", "Task", "Count"];
    let options = GridOptions {
        alignments: &[Align::Left, Align::Left, Align::Center, Align::Right],
        ..Default::default()
    };
    let labels = ["a", "b", "界", "7"];
    let mut seen = Vec::new();
    let frame = grid.draw(&mut ui, area, &headers, options, |r, c| {
        seen.push((r, c));
        Ok(labels[c])
    })?;
    assert_eq!(
        seen,
        (0..4)
            .flat_map(|r| (0..4).map(move |c| (r, c)))
            .collect::<Vec<_>>()
    );
    assert_eq!(frame.rows, 0..4);
    assert_eq!(frame.frozen, 1);
    assert_eq!(frame.track, Rect::new(79, 1, 1, 4));
    assert!(frame.thumb.h > 0);
    assert_eq!(frame.spans[0].separator(), Some(8));
    assert!(ui
        .cell_at(0, 1)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::REVERSE));
    let last = frame.spans[3];
    assert_eq!(ui.cell_at(last.x + last.width - 1, 1).unwrap().text(), "7");
    ui.render()?;
    grid.draw(&mut ui, area, &headers, options, |_, c| Ok(labels[c]))?;
    assert!(ui.render()?.is_empty());

    grid.handle(Event::Key {
        key: Key::End,
        mods: Modifiers {
            ctrl: true,
            ..Default::default()
        },
    })?;
    for (width, height) in [(20, 5), (1, 1), (2, 2), (3, 3), (8, 4), (80, 5)] {
        ui.resize(width, height)?;
        let area = ui.area();
        seen.clear();
        let frame = grid.draw(&mut ui, area, &headers, options, |r, c| {
            seen.push((r, c));
            Ok(format!("{r}:{c}"))
        })?;
        assert_eq!(frame.header.h, u32::from(height != 1));
        assert_eq!(frame.rows.end, 1_000_000);
        assert_eq!(frame.rows.len(), (height - frame.header.h) as usize);
        assert_eq!(seen.len(), frame.rows.len() * frame.spans.len());
        assert_eq!(seen.last(), Some(&(999_999, 3)));
        assert_eq!(frame.cell(999_999, 3).unwrap().y, height - 1);
        assert_eq!(frame.cell(0, 3), None);
        if width == 1 {
            assert_eq!(seen.len(), 1);
            assert_eq!(frame.cell(999_999, 0), None);
            assert_eq!(frame.frozen, 0);
            assert_eq!(frame.spans[0].separator(), None);
        }
    }
    Ok(())
}

#[test]
fn keyboard_range_and_host_controlled_sort() -> Result<()> {
    let mut grid = DataGrid::new(8, &[6, 10], 0)?;
    grid.select(4, 1, false)?;
    grid.select(2, 0, true)?;
    grid.handle(Event::Key {
        key: Key::Up,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    })?;
    let state = grid.state()?;
    assert_eq!((state.selected_rows, state.selected_columns), (1..5, 0..2));
    let mut ui = Tidal::new(20, 6)?;
    ui.set_mode(Mode::Mono)?;
    let area = ui.area();
    let headers = ["ID", "Name"];
    let frame = grid.draw(&mut ui, area, &headers, Default::default(), |_, _| Ok(""))?;
    let anchor = frame.cell(4, 1).unwrap();
    let style = ui.cell_at(anchor.x, anchor.y).unwrap().style;
    assert!(style.attrs.contains(Attrs::UNDERLINE));
    assert_eq!(grid.handle(key(Key::Escape))?, GridEffect::Changed);
    assert_eq!(grid.state()?.selected_rows, 1..2);
    assert_eq!(grid.handle(key(Key::Tab))?, GridEffect::Ignored);
    let sort = key(Key::Character('s'));
    let asc = GridSort {
        column: 0,
        order: GridOrder::Ascending,
    };
    assert_eq!(grid.handle(sort)?, GridEffect::Sort(asc));
    assert_eq!(grid.state()?.sort, None);
    grid.set_sort(Some(asc))?;
    assert_eq!(grid.state()?.sort, Some(asc));
    let inactive = GridOptions {
        focused: false,
        ..Default::default()
    };
    let frame = grid.draw(&mut ui, area, &headers, inactive, |_, _| Ok(""))?;
    assert_eq!(ui.cell_at(5, 0).unwrap().text(), "↑");
    let cursor = frame.cell(1, 0).unwrap();
    let style = ui.cell_at(cursor.x, cursor.y).unwrap().style;
    assert!(style.attrs.contains(Attrs::UNDERLINE));
    assert!(!style.attrs.contains(Attrs::REVERSE));
    assert_eq!(
        grid.handle(sort)?,
        GridEffect::Sort(GridSort {
            order: GridOrder::Descending,
            ..asc
        })
    );
    grid.set_sort(None)?;
    assert_eq!(grid.state()?.sort, None);
    let wider = Event::Key {
        key: Key::Right,
        mods: Modifiers {
            alt: true,
            ..Default::default()
        },
    };
    assert_eq!(
        grid.handle(wider)?,
        GridEffect::Resized {
            column: 0,
            width: 7
        }
    );
    assert_eq!(grid.width(0), Some(7));
    Ok(())
}

#[test]
fn two_panes_use_absolute_hits_and_drag_cancel_restores_width() -> Result<()> {
    let mut ui = Tidal::new(40, 8)?;
    let mut grid = DataGrid::new(100, &[5, 8], 1)?;
    let mut other = DataGrid::new(2, &[8], 0)?;
    let area = Rect::new(17, 2, 40, 30);
    other.draw(
        &mut ui,
        Rect::new(1, 1, 10, 4),
        &["Left"],
        Default::default(),
        |_, _| Ok("saved"),
    )?;
    let frame = grid.draw(
        &mut ui,
        area,
        &["Task", "Owner"],
        Default::default(),
        |_, _| Ok("a"),
    )?;
    assert_eq!(frame.body, Rect::new(17, 3, 22, 5));
    let x = frame.spans[1].x;
    let separator = frame.spans[0].separator().unwrap();
    assert_eq!(
        grid.handle(mouse(MouseKind::Press, x, 2))?,
        GridEffect::Sort(GridSort {
            column: 1,
            order: GridOrder::Ascending
        })
    );
    grid.handle(mouse(MouseKind::Release, x, 2))?;
    grid.handle(mouse(MouseKind::Press, separator, 2))?;
    assert!(grid.state()?.dragging);
    assert_eq!(
        grid.handle(mouse(MouseKind::Move, separator + 2, 2))?,
        GridEffect::Changed
    );
    assert_eq!(grid.width(0), Some(7));
    assert_eq!(grid.handle(key(Key::Escape))?, GridEffect::Changed);
    assert!(!grid.state()?.dragging);
    assert_eq!(grid.width(0), Some(5));
    grid.handle(mouse(MouseKind::Press, separator, 2))?;
    assert_eq!(
        grid.handle(mouse(MouseKind::Release, separator + 2, 2))?,
        GridEffect::Resized {
            column: 0,
            width: 7
        }
    );

    let x = grid.with_layout(&mut ui, area, |ui, frame| {
        let cell = frame.cell(0, 1).unwrap();
        ui.text_clipped(cell.x, cell.y, cell.w, "custom", Style::default())?;
        Ok(cell.x)
    })?;
    assert!(ui.snapshot()?.contains("custom"));
    assert!(ui.snapshot()?.contains("saved"));
    grid.handle(key(Key::End))?;
    grid.handle(mouse(MouseKind::Press, x, 4))?;
    grid.handle(mouse(MouseKind::Release, x, 4))?;
    assert_eq!(
        grid.handle(key(Key::Enter))?,
        GridEffect::Activate { row: 1, column: 1 }
    );
    assert_eq!(other.state()?.row, Some(0));
    Ok(())
}

#[test]
fn cursor_bounds_follow_the_current_cell_in_the_committed_layout() -> Result<()> {
    let mut grid = DataGrid::new(5, &[3, 8, 5], 1)?;
    let mut ui = Tidal::new(16, 5)?;
    let area = Rect::new(3, 2, 30, 6);
    let enter = key(Key::Enter);
    assert_eq!(grid.cursor_bounds(), None);
    grid.handle(key(Key::Down))?;
    assert_eq!(
        grid.handle(enter)?,
        GridEffect::Activate { row: 1, column: 0 }
    );

    grid.select(1, 2, false)?;
    let frame = grid.draw(
        &mut ui,
        area,
        &["ID", "Job", "State"],
        Default::default(),
        |_, _| Ok("x"),
    )?;
    assert_eq!(frame.frozen, 1);
    assert_eq!(frame.cell(1, 1), None);
    let active = frame.cell(1, 2).unwrap();
    assert_eq!(active, Rect::new(7, 4, 5, 1));
    assert_eq!(grid.cursor_bounds(), Some(active));
    grid.handle(key(Key::Up))?;
    assert_eq!(grid.cursor_bounds(), Some(Rect::new(7, 3, 5, 1)));
    grid.handle(key(Key::Left))?;
    assert_eq!(grid.cursor_bounds(), None);
    grid.handle(key(Key::Left))?;
    assert_eq!(grid.cursor_bounds(), Some(Rect::new(3, 3, 3, 1)));
    grid.append_rows(1)?;
    assert_eq!(grid.cursor_bounds(), Some(Rect::new(3, 3, 3, 1)));
    grid.handle(key(Key::End))?;
    assert_eq!(grid.cursor_bounds(), None);
    assert_eq!(
        grid.handle(enter)?,
        GridEffect::Activate { row: 5, column: 0 }
    );

    grid.with_layout(&mut ui, area, |ui, frame| {
        ui.fill(frame.cell(5, 0).unwrap(), 'x', Style::default());
        Ok(())
    })?;
    assert_eq!(grid.cursor_bounds(), Some(Rect::new(3, 4, 3, 1)));
    grid.set_width(0, 2)?;
    assert_eq!(grid.cursor_bounds(), None);
    Ok(())
}

#[test]
fn failed_or_hidden_draw_requires_a_visible_repaint_even_after_navigation() -> Result<()> {
    let mut ui = Tidal::new(12, 3)?;
    let area = ui.area();
    let mut grid = DataGrid::new(2, &[10], 0)?;
    let headers = ["ID"];
    let enter = key(Key::Enter);
    let paint = |grid: &mut DataGrid, ui: &mut Tidal, area, jobs: [&str; 2]| {
        grid.draw(ui, area, &headers, Default::default(), |row, _| {
            Ok(jobs[row])
        })
        .map(|_| ())
    };
    paint(&mut grid, &mut ui, area, ["a/1", "b/2"])?;
    let before = ui.snapshot()?;
    grid.set_rows(2)?;
    assert_eq!(grid.cursor_bounds(), None);
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
    grid.select(1, 0, false)?; // Restoring a record ID isn't a keyboard choice.
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
    grid.select(0, 0, false)?;
    grid.handle(key(Key::Up))?; // Already at the edge.
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
    grid.handle(key(Key::Down))?;
    assert_eq!(
        grid.handle(enter)?,
        GridEffect::Activate { row: 1, column: 0 }
    );
    assert_eq!(grid.cursor_bounds(), None);

    assert_eq!(
        grid.draw(&mut ui, area, &headers, Default::default(), |row, _| {
            if row == 0 {
                Ok("c/3")
            } else {
                Err(Error::Render)
            }
        }),
        Err(Error::Render)
    );
    assert_eq!(ui.snapshot()?, before);
    assert_eq!(grid.cursor_bounds(), None);
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
    grid.set_rows(2)?;
    grid.handle(key(Key::Up))?;
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);

    let jobs = ["c/3", "d/4"];
    paint(&mut grid, &mut ui, area, jobs)?;
    assert_eq!(
        grid.handle(enter)?,
        GridEffect::Activate { row: 0, column: 0 }
    );
    assert_eq!(grid.cursor_bounds(), Some(Rect::new(0, 1, 10, 1)));
    paint(&mut grid, &mut ui, Rect::new(12, 0, 5, 3), jobs)?;
    grid.handle(key(Key::Down))?;
    assert_eq!(grid.cursor_bounds(), None);
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
    ui.resize(4, 1)?;
    paint(&mut grid, &mut ui, area, jobs)?;
    // One column is reserved for the scrollbar.
    assert_eq!(grid.cursor_bounds(), Some(Rect::new(0, 0, 3, 1)));
    assert_eq!(
        grid.handle(enter)?,
        GridEffect::Activate { row: 1, column: 0 }
    );
    grid.set_rows(0)?;
    paint(&mut grid, &mut ui, area, jobs)?;
    assert_eq!(grid.cursor_bounds(), None);
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
    Ok(())
}

#[test]
fn failed_paint_and_source_replacement_block_stale_activation() -> Result<()> {
    let mut ui = Tidal::new(16, 4)?;
    let mut grid = DataGrid::new(3, &[8], 0)?;
    let area = ui.area();
    let headers = ["Item"];
    let options = GridOptions::default();
    let click = mouse(MouseKind::Press, 1, 2);
    let enter = key(Key::Enter);
    let assert_stale = |grid: &mut DataGrid, ui: &mut Tidal| -> Result<()> {
        assert_eq!(grid.cursor_bounds(), None);
        assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
        grid.handle(click)?;
        assert_eq!(grid.handle(enter)?, GridEffect::Ignored);
        grid.draw(ui, area, &headers, options, |_, _| Ok("shown"))?;
        Ok(())
    };
    grid.draw(&mut ui, area, &headers, options, |_, _| Ok("shown"))?;
    let before = ui.snapshot()?;
    grid.set_rows(3)?;
    assert_stale(&mut grid, &mut ui)?;

    let invalid = GridOptions {
        alignments: &[Align::Left; 2],
        ..options
    };
    assert_eq!(
        grid.draw(&mut ui, area, &headers, invalid, |_, _| Ok("new")),
        Err(Error::InvalidGrid)
    );
    assert_stale(&mut grid, &mut ui)?;

    assert_eq!(
        grid.draw(&mut ui, area, &headers, options, |r, _| {
            if r == 1 {
                Err(Error::Render)
            } else {
                Ok("new")
            }
        }),
        Err(Error::Render)
    );
    assert_eq!(ui.snapshot()?, before);
    assert_stale(&mut grid, &mut ui)?;
    assert_eq!(
        grid.with_layout(&mut ui, area, |_, _| Err::<(), _>(Error::Render)),
        Err(Error::Render)
    );
    assert_stale(&mut grid, &mut ui)?;
    grid.handle(click)?;
    assert_eq!(
        grid.handle(enter)?,
        GridEffect::Activate { row: 1, column: 0 }
    );
    grid.handle(click)?;
    assert!(grid.state()?.dragging);
    assert_eq!(
        grid.draw(&mut ui, area, &headers, options, |_, _| Err::<&str, _>(
            Error::Render
        )),
        Err(Error::Render)
    );
    grid.handle(mouse(MouseKind::Release, 1, 3))?;
    assert!(!grid.state()?.dragging);
    assert_eq!(grid.handle(enter)?, GridEffect::Ignored);

    let hidden = grid.draw(
        &mut ui,
        Rect::new(30, 0, 10, 4),
        &headers,
        options,
        |_, _| -> Result<&str> { panic!("outside the screen") },
    )?;
    assert!(hidden.rows.is_empty() && hidden.spans.is_empty());
    assert_eq!(
        grid.with_layout(&mut ui, area, |ui, _| ui.resize(20, 4)),
        Err(Error::InvalidGrid)
    );
    assert_eq!(
        grid.with_layout(&mut ui, area, |ui, _| {
            ui.resize(12, 4)?;
            ui.resize(20, 4)
        }),
        Err(Error::InvalidGrid)
    );
    assert_eq!(grid.handle(click)?, GridEffect::Ignored);
    Ok(())
}

#[test]
fn oversized_visible_batch_is_rejected_atomically() -> Result<()> {
    let mut ui = Tidal::new(10, 17)?;
    let area = ui.area();
    let mut grid = DataGrid::new(16, &[8], 0)?;
    let before = ui.snapshot()?;
    let long = "a".repeat(1 << 20);
    assert_eq!(
        grid.draw(&mut ui, area, &["h"], Default::default(), |_, _| Ok(&long)),
        Err(Error::GridBatchFull)
    );
    assert_eq!(ui.snapshot()?, before);
    Ok(())
}

#[test]
fn live_appends_preserve_the_anchor_and_reject_overflow() -> Result<()> {
    let mut grid = DataGrid::new(8, &[8, 14], 0)?;
    grid.select(3, 1, true)?;
    grid.append_rows(1)?;
    assert_eq!(grid.state()?.selected_rows, 0..4);
    assert_eq!(grid.state()?.selected_columns, 0..2);
    grid.append_rows(u32::MAX as usize - 9)?;
    grid.append_rows(0)?;
    let before = grid.state()?;
    assert_eq!(before.rows, u32::MAX as usize);
    assert_eq!(grid.append_rows(1), Err(Error::InvalidGrid));
    assert_eq!(grid.state()?, before);
    grid.set_rows(8)?;
    assert_eq!(grid.state()?.selected_rows, 3..4);
    Ok(())
}

#[test]
fn a_live_grid_can_reconcile_capture_after_routing_or_redrawing() -> Result<()> {
    use tidal_kit::{FocusRegion, FocusRouter};
    let mut ui = Tidal::new(60, 8)?;
    let area = Rect::new(0, 0, 30, 8);
    let regions = [
        FocusRegion::new(1, area).capture(),
        FocusRegion::new(2, Rect::new(30, 0, 30, 8)),
    ];
    let mut focus = FocusRouter::new(2)?;
    let mut grid = DataGrid::new(8, &[8, 14], 0)?;
    for interruption in 0..4 {
        focus.sync(&ui, &regions, false)?;
        let edge = grid
            .draw(
                &mut ui,
                area,
                &["ID", "Alert"],
                Default::default(),
                |_, _| Ok("x"),
            )?
            .spans[0]
            .separator()
            .unwrap();
        for event in [
            mouse(MouseKind::Press, edge, 0),
            mouse(MouseKind::Move, edge + 4, 0),
        ] {
            assert_eq!(focus.route(event).unwrap().target, Some(1));
            grid.handle(event)?;
        }
        grid.append_rows(1)?;
        focus.sync(&ui, &regions, false)?;
        assert_eq!(focus.captured(), Some(1));
        assert_eq!(grid.width(0), Some(12));
        assert!(grid.state()?.dragging);
        match interruption {
            0 => {
                focus.route(key(Key::Tab)).unwrap();
            }
            1 => {
                let hover = Event::Mouse {
                    button: Button::None,
                    kind: MouseKind::Move,
                    x: 50,
                    y: 2,
                    mods: Default::default(),
                };
                assert_eq!(focus.route(hover).unwrap().target, Some(2));
            }
            2 => focus.sync(&ui, &regions[1..], false)?,
            _ => {
                let release = mouse(MouseKind::Release, edge + 4, 0);
                assert_eq!(focus.route(release).unwrap().target, Some(1));
                grid.handle(release)?;
            }
        }
        assert_eq!(focus.captured(), None);
        assert_eq!(grid.cancel_drag(), interruption != 3);
        assert_eq!(grid.width(0), Some(if interruption == 3 { 12 } else { 8 }));
        assert!(!grid.cancel_drag());
        focus.sync(&ui, &regions, false)?;
        let click = mouse(MouseKind::Press, 0, 4);
        assert_eq!(focus.route(click).unwrap().target, Some(1));
        grid.handle(click)?;
        assert_eq!(grid.state()?.row, Some(3));
        let release = mouse(MouseKind::Release, 0, 4);
        focus.route(release).unwrap();
        grid.handle(release)?;
    }
    Ok(())
}
