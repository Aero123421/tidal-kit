use tidal_kit::{
    Attrs, Button, Error, Event, Field, FieldResult::*, FieldState, Key, Modifiers, MouseKind,
    Rect, Result, Theme, Tidal, MAX_TEXT_BYTES,
};

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Modifiers::default(),
    }
}

#[test]
fn single_line_edits_preserve_selection_on_rejection() -> Result<()> {
    for max in [0, Field::MAX_BYTES + 1, usize::MAX] {
        assert!(matches!(Field::new("", max), Err(Error::Field)));
    }
    let mut field = Field::new("A海", 4)?;
    field.handle(Event::Key {
        key: Key::Left,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    })?;
    let selected = FieldState {
        cursor: 1,
        selection: 1..4,
        rejected: false,
    };
    assert_eq!(field.state()?, selected);
    assert_eq!(field.insert("")?, Ignored);
    assert_eq!(field.state()?, selected);
    for bad in [
        "\0", "\r", "\n", "\t", "\x1b", "\u{85}", "\u{202e}", "12345",
    ] {
        assert!(Field::new(bad, 4).is_err());
        assert_eq!(field.set(bad), Err(Error::Field));
        assert_eq!(field.insert(bad)?, Rejected);
        assert_eq!(field.text()?, "A海");
        assert_eq!(
            field.state()?,
            FieldState {
                rejected: true,
                ..selected.clone()
            }
        );
        assert_eq!(field.handle(key(Key::Enter))?, Rejected);
    }
    assert_eq!(field.handle(key(Key::Escape))?, Cancelled);
    assert_eq!(field.state()?, selected);
    assert_eq!(field.insert(b"\xff")?, Rejected);
    assert_eq!(field.insert("日")?, Edited);
    assert_eq!(field.text()?, "A日");
    assert_eq!(field.handle(key(Key::Enter))?, Submitted);
    assert_eq!(field.handle(key(Key::Tab))?, Ignored);
    assert_eq!(field.handle(key(Key::Character('!')))?, Rejected);
    assert_eq!(field.handle(key(Key::Left))?, Moved);
    assert_eq!(field.handle(key(Key::Enter))?, Rejected);
    field.set("")?;
    assert_eq!(field.handle(key(Key::Enter))?, Submitted);
    assert_eq!(field.text_into(&mut [])?, "");
    Ok(())
}

#[test]
fn validation_is_stale_after_equal_length_replacement_and_reverting() -> Result<()> {
    let mut field = Field::new("a海", 4)?;
    let original = field.revision();
    let current = |field: &Field| field.revision() == original && field.can_submit();
    assert_eq!(field.handle(key(Key::Left))?, Moved);
    field.select_bytes(1, 4)?;
    assert!(current(&field));

    assert_eq!(field.insert("long")?, Rejected);
    assert_eq!(field.set("bad\n"), Err(Error::Field));
    assert_eq!(field.revision(), original);
    assert!(!current(&field));
    field.handle(key(Key::Escape))?;
    assert!(current(&field));

    assert_eq!(field.insert("岸")?, Edited);
    let replacement = field.revision();
    assert_ne!(replacement, original);
    assert_eq!(field.text()?, "a岸");
    field.set("a海")?;
    assert_ne!(field.revision(), replacement);
    assert_ne!(field.revision(), original);
    assert!(!current(&field));
    Ok(())
}

#[test]
fn paste_is_atomic_and_focus_loss_discards_partial_bytes() -> Result<()> {
    let mut field = Field::new("a", 5)?;
    let original = field.revision();
    for bad in [&b"b\r\nc"[..], b"12345", b"b\xff"] {
        field.handle(Event::PasteBegin)?;
        for &byte in bad {
            assert_eq!(field.handle(Event::PasteByte(byte))?, Ignored);
        }
        assert_eq!(field.text()?, "a");
        assert_eq!(field.handle(Event::PasteEnd)?, Rejected);
        assert_eq!(field.revision(), original);
    }
    for event in [
        Event::PasteBegin,
        Event::PasteByte(b'b'),
        Event::Focus(false),
        Event::Focus(true),
    ] {
        field.handle(event)?;
    }
    assert_eq!(field.handle(Event::PasteEnd)?, Rejected);
    assert_eq!(field.text()?, "a");
    assert_eq!(field.revision(), original);
    field.handle(key(Key::Escape))?;
    assert!(field.can_submit());
    field.handle(Event::PasteBegin)?;
    for byte in "海".bytes() {
        field.handle(Event::PasteByte(byte))?;
        assert_eq!(field.revision(), original);
        assert!(!field.can_submit());
    }
    assert_eq!(field.handle(Event::PasteEnd)?, Edited);
    assert_ne!(field.revision(), original);
    assert!(field.can_submit());
    assert_eq!(field.text()?, "a海");
    let mut buffer = [42; 6];
    assert_eq!(field.text_into(&mut buffer[..3]), Err(Error::Field));
    assert_eq!(buffer, [42; 6]);
    assert_eq!(field.text_into(&mut buffer)?, "a海");
    assert_eq!(&buffer[4..], &[42; 2]);
    Ok(())
}

#[test]
fn draw_and_drag_in_absolute_cells() -> Result<()> {
    let mut ui = Tidal::new(16, 4)?;
    let mut field = Field::new("", 64)?;
    let area = Rect::new(2, 1, 12, 2);
    let theme = Theme::HIGH_CONTRAST_DARK;
    ui.text(3, 2, "untouched", Default::default())?;
    field.draw(&mut ui, area, "Search", true, theme)?;
    assert!(ui.snapshot()?.contains("Search"));
    assert_eq!(ui.text_cursor(), Some((2, 1)));
    field.set("A海B")?;
    field.draw(&mut ui, area, "", true, theme)?;
    assert_eq!(ui.text_cursor(), Some((6, 1)));
    let mouse = |kind, x| Event::Mouse {
        kind,
        x,
        y: 1,
        button: Button::Left,
        mods: Default::default(),
    };
    assert_eq!(field.handle(mouse(MouseKind::Press, 3))?, Moved);
    field.draw(&mut ui, area, "", true, theme)?;
    assert_eq!(ui.text_cursor(), Some((3, 1)));
    let caret = ui.cell_at(3, 1).unwrap();
    assert_eq!((caret.text(), caret.width), ("海", 2));
    assert!(caret.style.attrs.contains(Attrs::REVERSE));
    field.handle(mouse(MouseKind::Move, 5))?;
    field.handle(mouse(MouseKind::Release, 5))?;
    assert_eq!(field.state()?.selection, 1..4);
    assert_eq!(field.insert("x")?, Edited);
    assert_eq!(field.text()?, "AxB");
    field.draw(&mut ui, area, "", false, theme)?;
    assert_eq!(ui.text_cursor(), None);
    assert!(ui.snapshot()?.contains("untouched"));
    assert_eq!(
        field.draw(&mut ui, area, &"x".repeat(MAX_TEXT_BYTES + 1), true, theme),
        Err(Error::TextTooLong)
    );
    Ok(())
}

#[test]
fn maximum_capacity_and_oversized_edits() -> Result<()> {
    let mut full = "x".repeat(Field::MAX_BYTES);
    let mut field = Field::new(&full, Field::MAX_BYTES)?;
    assert_eq!(field.text()?, full);
    full.push('!');
    assert_eq!(field.set(&full), Err(Error::Field));
    assert!(field.state()?.rejected);
    assert_eq!(field.insert(&full)?, Rejected);
    assert_eq!(field.text()?.len(), Field::MAX_BYTES);
    Ok(())
}

#[test]
fn byte_selections_expand_glyphs_and_keep_rejection() -> Result<()> {
    let mut field = Field::new("A海e\u{301}", 32)?;
    field.select_bytes(7, 5)?;
    let selected = field.state()?;
    assert_eq!(selected.selection, 4..7);
    assert_eq!(selected.cursor, 4);
    assert_eq!(field.selected_text()?, "e\u{301}");
    // A truncating conversion on 64-bit hosts would turn this into offset 0.
    let overflow = 1usize.checked_shl(32).unwrap_or(usize::MAX);
    for bad in [2, 6, 8, overflow] {
        assert_eq!(field.select_bytes(bad, 0), Err(Error::Field));
        assert_eq!(field.select_bytes(0, bad), Err(Error::Field));
        assert_eq!(field.state()?, selected);
    }
    field.handle(Event::PasteBegin)?;
    field.handle(Event::PasteByte(b'x'))?;
    field.select_bytes(5, 5)?;
    assert_eq!(field.state()?.selection, 4..4);
    assert_eq!(field.selected_text()?, "");
    assert!(field.state()?.rejected);
    field.select_bytes(1, 4)?;
    assert_eq!(field.selected_text()?, "海");
    assert_eq!(field.handle(key(Key::Enter))?, Rejected);
    assert_eq!(field.insert("B")?, Edited);
    assert_eq!(field.text()?, "ABe\u{301}");
    Ok(())
}

#[test]
fn external_submission_respects_pending_and_rejected_edits() -> Result<()> {
    let mut field = Field::new("", 16)?;
    field.cancel_paste();
    assert!(field.can_submit());
    assert_eq!(field.submission()?.as_deref(), Some(""));
    field.set("海岸")?;
    field.select_bytes(3, 0)?;
    let before = field.state()?;
    field.handle(Event::PasteBegin)?;
    field.handle(Event::PasteByte(b'x'))?;
    assert!(!field.can_submit());
    assert_eq!(field.submission()?, None);
    assert_eq!(field.state()?, before);
    assert_eq!(field.text()?, "海岸");
    field.cancel_paste();
    field.cancel_paste();
    assert!(field.state()?.rejected);
    assert_eq!(field.selected_text()?, "海");
    assert_eq!(field.submission()?, None);
    assert_eq!(field.handle(key(Key::Escape))?, Cancelled);
    assert_eq!(field.submission()?.as_deref(), Some("海岸"));
    field.handle(Event::PasteBegin)?;
    field.handle(Event::PasteByte(b'x'))?;
    assert_eq!(field.submission()?, None);
    assert_eq!(field.handle(Event::PasteEnd)?, Edited);
    assert_eq!(field.submission()?.as_deref(), Some("x岸"));
    assert_eq!(field.insert("\n")?, Rejected);
    assert_eq!(field.submission()?, None);
    Ok(())
}

#[test]
fn persian_non_joiner_survives_typing_and_bracketed_paste() -> Result<()> {
    use tidal_kit::{measure, Parser, TextArea};

    let word = "می\u{200c}خواهم";
    assert_eq!(measure(word)?, 7);
    for input in [word.to_owned(), format!("\x1b[200~{word}\x1b[201~")] {
        let mut field = Field::new("", word.len())?;
        let mut draft = TextArea::new("", 128)?;
        let mut parser = Parser::new()?;
        let mut events = Vec::new();
        for byte in input.as_bytes().chunks(1) {
            parser.feed(byte, |e| events.push(e));
        }
        for event in events {
            field.handle(event)?;
            draft.handle(event)?;
        }
        assert_eq!(field.submission()?.as_deref(), Some(word));
        assert_eq!(draft.text()?, word);
        let mut ui = Tidal::new(12, 1)?;
        let row = ui.area();
        field.draw(&mut ui, row, "", true, Theme::default())?;
        assert_eq!(ui.text_cursor(), Some((7, 0)));
        assert_eq!(ui.cell_at(1, 0).unwrap().text(), "ی\u{200c}");
        assert_eq!(ui.snapshot()?.trim_end(), word);
    }
    Ok(())
}

#[test]
fn styled_editors_preserve_selection_and_ime_and_patch_only_their_cells() -> Result<()> {
    use tidal_kit::{
        DesignPart, DesignState, DesignSystem, Mode, StylePatch, TextArea, ThemePreset,
    };
    let area = Rect::new(2, 1, 16, 2);
    let focused = DesignState::FOCUSED;
    let disabled = DesignState::DISABLED;
    for (width, height, preset) in [
        (24, 6, ThemePreset::Harbor),
        (80, 24, ThemePreset::Paper),
        (24, 6, ThemePreset::HighContrastDark),
    ] {
        let theme = Theme::preset(preset)?;
        let sys = DesignSystem {
            theme: (preset != ThemePreset::Harbor).then_some(theme),
            styles: &[(
                DesignPart::Field,
                StylePatch {
                    add: Attrs::UNDERLINE,
                    ..Default::default()
                },
            )],
            ..Default::default()
        };
        let mut ui = Tidal::new(width, height)?;
        let mut field = Field::new("", 64)?;
        let mut editor = TextArea::new("東京\nB", 64)?;
        field.draw_styled(&mut ui, area, "Search", DesignState::default(), &sys)?;
        let hint = ui.cell_at(2, 1).unwrap();
        assert_eq!((hint.text(), hint.style.fg), ("S", theme.muted));
        assert!(hint.style.attrs.contains(Attrs::UNDERLINE));
        field.set("東京")?;
        field.select_bytes(0, 6)?;
        editor.select_bytes(0, 6)?;
        for multiline in [false, true] {
            ui.set_mode(Mode::Rgb)?;
            ui.clear(0);
            if multiline {
                editor.draw(&mut ui, area, true, theme)?;
            } else {
                field.draw(&mut ui, area, "", true, theme)?;
            }
            let cells = [(2, 1), (4, 1), (6, 1), (2, 2)];
            let mut expected = cells.map(|(x, y)| ui.cell_at(x, y).unwrap());
            for cell in &mut expected[..if multiline { 4 } else { 3 }] {
                cell.style.attrs |= Attrs::UNDERLINE;
            }
            let mut draw = |ui: &mut Tidal, state| {
                if multiline {
                    editor.draw_styled(ui, area, state, &sys)
                } else {
                    field.draw_styled(ui, area, "", state, &sys)
                }
            };
            ui.clear(0);
            draw(&mut ui, focused)?;
            assert_eq!(ui.text_cursor(), Some((6, 1)));
            assert_eq!(cells.map(|(x, y)| ui.cell_at(x, y).unwrap()), expected);
            assert!(draw(&mut ui, DesignState::SELECTED).is_err());
            assert_eq!(ui.text_cursor(), Some((6, 1)));
            ui.set_mode(Mode::Mono)?;
            ui.clear(0);
            draw(&mut ui, focused | disabled)?;
            assert_eq!(ui.text_cursor(), None);
            let inactive = ui.cell_at(2, 1).unwrap();
            assert!(inactive.style.attrs.contains(Attrs::UNDERLINE));
            let attr = if preset == ThemePreset::HighContrastDark {
                Attrs::ITALIC
            } else {
                Attrs::DIM
            };
            assert!(inactive.style.attrs.contains(attr));
            draw(&mut ui, disabled)?;
            assert_eq!(ui.cell_at(2, 1), Some(inactive));
        }
        assert_eq!(field.selected_text()?, "東京");
        assert_eq!(editor.selected_text()?, "東京");
        assert_eq!(
            field.draw_styled(
                &mut ui,
                area,
                &"x".repeat(MAX_TEXT_BYTES + 1),
                focused,
                &sys
            ),
            Err(Error::TextTooLong)
        );
    }
    Ok(())
}
