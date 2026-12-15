use tidal_kit::{
    Button, Command, CommandPalette, CommandResult, DiffInfo, DiffView, Error, Event, Key,
    MouseKind, Rect, Result, Theme, Tidal,
};

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Default::default(),
    }
}

fn paste(menu: &mut CommandPalette, bytes: &[u8]) -> CommandResult {
    menu.handle(Event::PasteBegin);
    for &byte in bytes {
        menu.handle(Event::PasteByte(byte));
    }
    menu.handle(Event::PasteEnd)
}

#[test]
fn palette_copies_registry_and_never_activates_disabled_or_stale_entries() -> Result<()> {
    use CommandResult::*;
    let mut menu = {
        let alias = String::from("Équipe");
        let title = String::from("Build");
        CommandPalette::new(&[
            Command::new("Rebuild"),
            Command {
                aliases: &[&alias],
                shortcut: "F5",
                ..Command::new(&title)
            },
            Command {
                disabled: Some("No workspace"),
                ..Command::new(&title)
            },
        ])?
    };
    assert_eq!(menu.count(), 3);
    assert_eq!(paste(&mut menu, b"build"), Changed);
    assert_eq!(menu.selected(), Some(1)); // prefix outranks substring
    let mut ui = Tidal::new(43, 9)?;
    let area = Rect::new(3, 2, 35, 6);
    menu.draw(&mut ui, area, Theme::default())?;
    assert!(ui.snapshot()?.contains("F5"));
    let press = Event::Mouse {
        button: Button::Left,
        kind: MouseKind::Press,
        x: 5,
        y: 4,
        mods: Default::default(),
    };
    assert_eq!(menu.handle(press), Changed);
    assert_eq!(menu.handle(key(Key::Enter)), Disabled(2));
    menu.draw(&mut ui, area, Theme::default())?;
    assert!(ui.snapshot()?.contains("No workspace"));
    assert_eq!(paste(&mut menu, " éq".as_bytes()), Changed);
    assert_eq!(menu.count(), 1);
    assert_eq!(menu.handle(press), Ignored); // stale hit area
    assert_eq!(menu.handle(key(Key::Enter)), Ignored);
    menu.draw(&mut ui, area, Theme::default())?;
    assert_eq!(menu.handle(key(Key::Enter)), Chosen(1));
    for invalid in [&b"\xff"[..], b"\r", &vec![b'x'; 1025]] {
        assert_eq!(paste(&mut menu, invalid), Rejected);
        assert_eq!(menu.handle(key(Key::Enter)), Rejected);
        assert_eq!(menu.query(), "build éq");
        assert_eq!(menu.selected(), Some(1));
    }
    menu.handle(Event::PasteBegin);
    assert_eq!(menu.handle(key(Key::Enter)), Rejected);
    menu.reset();
    assert_eq!(menu.query(), "");
    assert_eq!(menu.handle(Event::Unknown([1, 1, 0, 0, 0, 0])), Ignored);
    assert_eq!(menu.handle(key(Key::Escape)), Cancelled);
    assert_eq!(paste(&mut menu, b"missing"), Changed);
    assert_eq!(menu.selected(), None);
    assert_eq!(menu.handle(key(Key::Enter)), Ignored);
    Ok(())
}

#[test]
fn palette_preserves_query_but_waits_for_a_new_surface() -> Result<()> {
    use CommandResult::*;
    let mut menu = CommandPalette::new(&[Command::new("Open"), Command::new("Close")])?;
    let enter = key(Key::Enter);
    assert_eq!(menu.handle(enter), Chosen(0)); // Keyboard-only use.
    let area = Rect::new(0, 0, 30, 6);
    {
        let mut ui = Tidal::new(30, 6)?;
        menu.draw(&mut ui, area, Theme::default())?;
        menu.handle(Event::PasteBegin);
        menu.handle(Event::PasteByte(b'c'));
    }
    menu.handle(Event::PasteByte(b'l'));
    assert_eq!(menu.handle(Event::PasteEnd), Changed);
    assert_eq!(menu.query(), "cl");
    assert_eq!(menu.selected(), Some(1));
    assert_eq!(menu.handle(enter), Ignored);
    let mut ui = Tidal::new(30, 6)?;
    menu.draw(&mut ui, area, Theme::default())?;
    assert_eq!(menu.handle(enter), Chosen(1));
    Ok(())
}

#[test]
fn registry_field_and_capacity_boundaries() -> Result<()> {
    let mut menu = CommandPalette::new(&[])?;
    assert_eq!(menu.count(), 0);
    assert_eq!(menu.handle(key(Key::Enter)), CommandResult::Ignored);
    let cmd = Command::new("X");
    for invalid in [
        Command::new(""),
        Command::new("bad\0field"),
        Command {
            aliases: &[""],
            ..cmd
        },
        Command {
            aliases: &["bad\n"],
            ..cmd
        },
        Command {
            shortcut: "\x7f",
            ..cmd
        },
        Command {
            disabled: Some(""),
            ..cmd
        },
        Command {
            disabled: Some("\u{0085}"),
            ..cmd
        },
    ] {
        assert!(matches!(
            CommandPalette::new(&[invalid]),
            Err(Error::InvalidCommands)
        ));
    }
    let aliases = vec!["x"; 65537];
    let with_aliases = Command {
        aliases: &aliases[..65536],
        ..cmd
    };
    assert_eq!(CommandPalette::new(&[with_aliases])?.count(), 1);
    assert!(matches!(
        CommandPalette::new(&[
            with_aliases,
            Command {
                aliases: &["y"],
                ..cmd
            }
        ]),
        Err(Error::InvalidCommands)
    ));
    let commands = vec![cmd; 8193];
    assert_eq!(CommandPalette::new(&commands[..8192])?.count(), 8192);
    assert!(matches!(
        CommandPalette::new(&commands),
        Err(Error::InvalidCommands)
    ));
    let too_long = "x".repeat((1 << 20) - 3);
    // Three fields and the record terminator account for four more bytes.
    assert_eq!(
        CommandPalette::new(&[Command::new(&too_long[1..])])?.count(),
        1
    );
    assert!(matches!(
        CommandPalette::new(&[Command::new(&too_long)]),
        Err(Error::InvalidCommands)
    ));
    Ok(())
}

#[test]
fn patch_status_and_selection_survive_reflow() -> Result<()> {
    let patch=format!("--- a/old\n+++ b/new\n@@ -1 +1 @@\n-old\n+日本語{}\n@@ -9 +9 @@\n-a\n+b\n\\ No newline at end of file\n","x".repeat(130));
    let mut diff = DiffView::new(&patch)?;
    drop(patch);
    assert_eq!(
        diff.info()?,
        DiffInfo {
            files: 1,
            hunks: 2,
            additions: 2,
            deletions: 2,
            rows: 7,
            selected: Some(0),
            hunk: Some(0),
            split: false,
            offset: 0
        }
    );
    let mut ui = Tidal::new(76, 10)?;
    let paint = |diff: &mut DiffView, ui: &mut Tidal, width| {
        diff.draw(ui, Rect::new(4, 1, width, 8), Theme::HIGH_CONTRAST_DARK)
    };
    paint(&mut diff, &mut ui, 72)?;
    assert!(diff.handle(key(Key::Down))?);
    assert!(diff.handle(key(Key::Down))?);
    assert_eq!(diff.info()?.selected, Some(2));
    diff.set_split(true)?;
    paint(&mut diff, &mut ui, 72)?;
    let snapshot = ui.snapshot()?;
    assert!(snapshot
        .lines()
        .any(|row| row.contains("old") && row.contains("日本語")));
    assert!(diff.info()?.split);
    assert_eq!(diff.info()?.selected, Some(2));
    assert!(diff.handle(key(Key::Right))?);
    assert!(diff.info()?.offset > 0);
    assert!(diff.handle(key(Key::Character('n')))?);
    let info = diff.info()?;
    assert_eq!(
        (info.selected, info.hunk, info.offset),
        (Some(3), Some(1), 0)
    );
    paint(&mut diff, &mut ui, 71)?;
    assert!(!diff.info()?.split);
    assert_eq!(diff.info()?.selected, Some(3));
    paint(&mut diff, &mut ui, 72)?;
    assert!(diff.info()?.split);
    diff.set_split(false)?;
    paint(&mut diff, &mut ui, 72)?;
    assert!(!diff.info()?.split);
    assert!(!diff.handle(Event::PasteByte(b'p'))?);
    assert!(!diff.handle(Event::Unknown([1, 0, b'p' as u32, 0, 0, 0]))?);
    assert!(diff.handle(key(Key::Character('p')))?);
    assert_eq!(diff.info()?.hunk, Some(0));
    Ok(())
}

#[test]
fn patch_find_wraps_across_both_sides_and_preserves_selection_on_miss() -> Result<()> {
    let mut diff = DiffView::new("@@ -1 +1 @@\n-café\n+CAFÉ\n@@ -9 +9 @@\n thé\n")?;
    let mut ui = Tidal::new(80, 6)?;
    let area = ui.area();
    diff.set_split(true)?;
    diff.draw(&mut ui, area, Theme::default())?;
    assert!(diff.select_row(1));
    for (backwards, row) in [(false, 2), (false, 4), (false, 1), (true, 4), (true, 2)] {
        assert!(diff.find("É", backwards)?);
        assert_eq!(diff.info()?.selected, Some(row));
    }
    let info = diff.info()?;
    assert!(info.split);
    assert!(!diff.select_row(info.rows));
    assert!(!diff.select_row(usize::MAX));
    diff.clear_match();
    assert_eq!(diff.info()?, info);
    assert!(!diff.find("@@", false)?);
    assert!(!diff.find("", true)?);
    assert_eq!(diff.info()?, info);
    assert!(diff.select_row(0));
    assert_eq!(diff.info()?.selected, Some(0));
    Ok(())
}

#[test]
fn empty_malformed_and_oversized_patches() -> Result<()> {
    let mut ui = Tidal::new(18, 3)?;
    let mut empty = DiffView::new("")?;
    assert_eq!(empty.info()?, DiffInfo::default());
    let area = ui.area();
    empty.draw(&mut ui, area, Theme::default())?;
    assert!(ui.snapshot()?.contains("No changes"));
    assert!(!empty.handle(key(Key::Down))?);
    DiffView::new("@@ -1 +1 @@\n-a\0b\n+c\n")?;
    for invalid in ["invalid", "@@ -1 +1 @@\n-old\n", "@@ -0 +0 @@\n x\n"] {
        assert!(matches!(DiffView::new(invalid), Err(Error::Diff)));
    }
    let hunks = "@@ -1 +1 @@\n a\n".repeat(10_001);
    assert!(matches!(DiffView::new(&hunks), Err(Error::Diff)));
    let rows = format!("@@ -0,0 +1,100000 @@\n{}", "+x\n".repeat(100_000));
    assert!(matches!(DiffView::new(&rows), Err(Error::Diff)));
    let large = "x".repeat((8 << 20) + 1);
    assert!(matches!(DiffView::new(&large), Err(Error::Diff)));
    Ok(())
}

#[test]
fn patch_dusk_and_pointer_selection() -> Result<()> {
    let patch = "--- a/n.rs\n+++ b/n.rs\n@@ -1 +1 @@\n-let n = 1;\n+let n = 2;\n";
    let mut diff = DiffView::new(patch)?;
    let mut ui = Tidal::new(90, 8)?;
    let area = Rect::new(3, 1, 80, 6);
    assert!(!diff.select_at(70, 3));
    diff.draw_dusk(&mut ui, area)?;
    assert!(!diff.info()?.split);
    let frame = std::str::from_utf8(ui.render()?).unwrap();
    assert!(frame.contains("38;2;199;171;255")); // Dusk keyword
    assert!(diff.select_at(7, 4));
    assert_eq!(diff.info()?.selected, Some(2));
    diff.set_split(true)?;
    diff.draw_dusk(&mut ui, area)?;
    assert!(diff.select_at(7, 3));
    assert_eq!(diff.info()?.selected, Some(1));
    assert!(diff.select_at(70, 3));
    let row = diff.row(diff.info()?.selected.unwrap()).unwrap();
    assert_eq!(row.kind, tidal_kit::DiffRowKind::Added);
    assert_eq!(
        (row.index, row.path, row.new_line, row.text),
        (2, "b/n.rs", Some(1), "let n = 2;")
    );
    assert!(!diff.select_at(83, 3));
    assert!(!diff.select_at(7, 4));
    assert_eq!(diff.info()?.selected, Some(2));
    diff.draw(&mut ui, area, Theme::default())?;
    assert!(diff.select_at(7, 3));
    assert_eq!(diff.info()?.selected, Some(1));
    Ok(())
}

#[test]
fn patch_rows_preserve_source_coordinates_and_borrow_original_text() -> Result<()> {
    use tidal_kit::{DiffRow, DiffRowKind::*};
    let patch = concat!(
        "@@ -7,2 +9,2 @@ section\r\n",
        " \r\n--old\r\n++海\0\x1b\r\n",
        "\\ No newline at end of file\r\n",
        "--- a/旧\0name\ttime\r\n+++ /dev/null\r\n",
        "@@ -4294967295 +0,0 @@\r\n-deleted",
    );
    let view = DiffView::new(&patch.to_owned())?;
    let before = view.info()?;
    let rows = [
        (Header, "@@ -7,2 +9,2 @@ section", None, None),
        (Context, "", Some(7), Some(9)),
        (Removed, "-old", Some(8), None),
        (Added, "+海\0\x1b", None, Some(10)),
        (Note, "\\ No newline at end of file", None, None),
        (Header, "@@ -4294967295 +0,0 @@", None, None),
        (Removed, "deleted", Some(u32::MAX), None),
    ];
    assert_eq!(before.rows, rows.len());
    for (index, (kind, text, old_line, new_line)) in rows.into_iter().enumerate() {
        let hunk = usize::from(index >= 5);
        let path = if hunk == 0 { "(patch)" } else { "a/旧\0name" };
        assert_eq!(
            view.row(index),
            Some(DiffRow {
                index,
                kind,
                text,
                path,
                hunk,
                old_line,
                new_line
            })
        );
    }
    for index in [before.rows, u32::MAX as usize, usize::MAX] {
        assert!(view.row(index).is_none());
    }
    assert_eq!(view.info()?, before);
    assert!(DiffView::new("")?.row(0).is_none());
    Ok(())
}
