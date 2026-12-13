// Independent Rust consumer for review_parity.py.
use tidal_kit::{Command, CommandPalette, CommandResult, DiffView, Parser, Result, Theme, Tidal};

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
        println!("{}", screen.snapshot()?);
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
        println!("{}", screen.snapshot()?);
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
    Ok(())
}
