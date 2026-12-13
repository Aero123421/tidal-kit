// Independent Rust consumer for review_parity.py.
use tidal_kit::{Command, CommandPalette, CommandResult, DiffView, Parser, Result, Theme, Tidal};

fn emit(screen: &mut Tidal) -> Result<()> {
    println!("{}", screen.snapshot()?);
    print!("\0{}\0", std::str::from_utf8(screen.render()?).unwrap());
    Ok(())
}

fn main() -> Result<()> {
    let mut screen = Tidal::new(1, 1)?;
    let theme = Theme::default();
    let mut palette = CommandPalette::new(&[
        Command::new("Open"),
        Command {
            disabled: Some("Read only"),
            aliases: &["Équipe"],
            ..Command::new("Delete 海")
        },
        Command {
            shortcut: "Ctrl+R",
            aliases: &["inspect", "Équipe"],
            ..Command::new("Review 👩‍💻")
        },
    ])?;
    let mut parser = Parser::new()?;
    let mut send = |p: &mut CommandPalette, bytes: &[u8]| {
        let mut last = CommandResult::Ignored;
        for b in bytes {
            parser.feed(&[*b], |e| last = p.handle(e));
        }
        last
    };
    let mut frame = |p: &mut CommandPalette, w, h| -> Result<()> {
        screen.resize(w, h)?;
        let area = screen.area();
        p.draw(&mut screen, area, theme)?;
        emit(&mut screen)?;
        Ok(())
    };
    assert_eq!(
        send(&mut palette, "\x1b[200~éq\x1b[201~".as_bytes()),
        CommandResult::Changed
    );
    assert_eq!(palette.count(), 2);
    assert_eq!(palette.selected(), Some(1));
    assert_eq!(send(&mut palette, b"\r"), CommandResult::Disabled(1));
    frame(&mut palette, 48, 6)?;
    assert_eq!(send(&mut palette, b"\x1b[B\r"), CommandResult::Chosen(2));
    frame(&mut palette, 8, 2)?;
    frame(&mut palette, 48, 6)?;
    assert_eq!(
        send(&mut palette, b"\x1b[200~bad\r\x1b[201~"),
        CommandResult::Rejected
    );
    assert_eq!(send(&mut palette, b"\r"), CommandResult::Rejected);
    assert_eq!(palette.query(), "éq");
    frame(&mut palette, 48, 6)?;
    palette.reset();
    assert_eq!(palette.count(), 3);
    assert_eq!(palette.query(), "");
    assert_eq!(palette.selected(), Some(0));
    frame(&mut palette, 48, 6)?;

    let mut view = DiffView::new(include_str!("review.patch"))?;
    let mut frame = |view: &mut DiffView, w, h| -> Result<()> {
        screen.resize(w, h)?;
        let area = screen.area();
        view.draw(&mut screen, area, theme)?;
        emit(&mut screen)?;
        Ok(())
    };
    let info = view.info()?;
    assert_eq!(
        (
            info.files,
            info.hunks,
            info.additions,
            info.deletions,
            info.rows
        ),
        (1, 2, 3, 2, 8)
    );
    parser.feed(b"jjj", |e| assert!(view.handle(e).unwrap()));
    frame(&mut view, 84, 10)?;
    view.set_split(true)?;
    for w in [84, 71, 1, 72, 84] {
        if w == 72 {
            assert!(view.select_row(7) && view.find("NEW", false)?);
        }
        frame(&mut view, w, if w == 1 { 1 } else { 10 })?;
        if w == 72 {
            view.clear_match();
        }
        let info = view.info()?;
        assert_eq!(info.split, w >= 72);
        assert_eq!(info.selected, Some(3));
        assert_eq!(info.hunk, Some(0));
    }
    parser.feed(b"n", |e| assert!(view.handle(e).unwrap()));
    view.set_split(false)?;
    frame(&mut view, 84, 10)?;
    let info = view.info()?;
    assert_eq!(
        (info.split, info.selected, info.hunk),
        (false, Some(5), Some(1))
    );

    // Hit each side of a replacement, then the overview in both layouts.
    view.set_split(true)?;
    for (width, x, y, row, hunk) in [
        (84, 12, 3, 2, 0),
        (84, 54, 3, 3, 0),
        (84, 82, 0, 5, 1),
        (71, 66, 0, 0, 0),
    ] {
        screen.resize(width, 10)?;
        let area = screen.area();
        view.draw_dusk(&mut screen, area)?;
        assert!(view.select_at(x, y));
        view.draw_dusk(&mut screen, area)?;
        let info = view.info()?;
        assert_eq!(info.split, width >= 72);
        assert_eq!(info.selected, Some(row));
        assert_eq!(info.hunk, Some(hunk));
        emit(&mut screen)?;
    }

    use tidal_kit::{Bar, BarOptions};
    let bars = [
        Bar {
            up: 10,
            down: 5,
            muted: false,
        },
        Bar {
            down: 2,
            ..Bar::default()
        },
        Bar {
            up: 1,
            down: 1,
            muted: true,
        },
        Bar::default(),
    ];
    for width in [16, 3] {
        screen.resize(width, 10)?;
        let grouped = width < bars.len() as u32;
        let opts = BarOptions {
            selected: Some(1),
            logarithmic: grouped,
            monochrome: grouped,
        };
        let plot = screen.diverging_bars(screen.area(), &bars, opts)?;
        let band = plot.band(1).unwrap();
        let hit = plot.at(band.x + band.w - 1, plot.axis).unwrap();
        assert_eq!(hit, if grouped { 0..2 } else { 1..2 });
        emit(&mut screen)?;
    }
    Ok(())
}
