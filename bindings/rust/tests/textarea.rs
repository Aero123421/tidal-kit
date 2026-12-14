use tidal_kit::{
    Button, EditResult::*, Event, Key, Mode, Modifiers, MouseKind, Rect, Result, TextArea,
    TextAreaState, Theme, Tidal, Wrap, MAX_TEXT_BYTES,
};

fn ctrl(c: char) -> Event {
    Event::Key {
        key: Key::Character(c),
        mods: Modifiers {
            ctrl: true,
            ..Default::default()
        },
    }
}

#[test]
fn wrap_measures_editable_rows_and_preserves_pending_edits() -> Result<()> {
    let mut draft = TextArea::new("", 64)?;
    assert_eq!(draft.wrap()?, None);
    assert_eq!(draft.height_for_width(1, None)?, 1);
    draft.set("abcdef")?;
    assert_eq!(draft.height_for_width(3, None)?, 1);
    draft.set_wrap(Some(Wrap::Glyph))?;
    assert_eq!(draft.height_for_width(3, None)?, 3); // Last row holds the caret.
    assert_eq!(draft.height_for_width(3, Some(2))?, 2);
    assert_eq!(draft.height_for_width(3, Some(0))?, 0);
    assert_eq!(draft.height_for_width(0, None)?, 0);
    assert_eq!(draft.height_for_width(8192, None)?, 1);
    assert_eq!(
        draft.height_for_width(8193, None),
        Err(tidal_kit::Error::InvalidWrapWidth)
    );
    draft.set("A海B")?;
    assert_eq!(draft.wrap()?, Some(Wrap::Glyph));
    assert_eq!(draft.height_for_width(3, None)?, 2);

    draft.select_bytes(4, 1)?;
    let before = draft.state()?;
    let revision = draft.revision()?;
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    draft.set_wrap(Some(Wrap::Word))?;
    assert_eq!(draft.state()?, before);
    assert_eq!(draft.revision()?, revision);
    assert!(!draft.modified()?);
    assert_eq!(draft.handle(Event::PasteEnd)?, Edited);
    assert_eq!(draft.text()?, "AxB");
    draft.set_wrap(None)?;
    assert_eq!(draft.wrap()?, None);
    assert_eq!(draft.handle(ctrl('z'))?, Edited);
    assert_eq!(draft.text()?, "A海B");
    assert_eq!(draft.revision()?, revision);
    Ok(())
}

#[test]
fn prose_keeps_the_period_with_the_preceding_glyph_and_reserves_a_caret_row() -> Result<()> {
    let text = "海辺。明日";
    let mut draft = TextArea::new("", 64)?;
    draft.set_wrap(Some(Wrap::Prose))?;
    draft.set(text)?;
    assert_eq!(draft.wrap()?, Some(Wrap::Prose));
    assert_eq!(draft.height_for_width(4, None)?, 4);
    let mut ui = Tidal::new(4, 4)?;
    let area = ui.area();
    draft.draw(&mut ui, area, true, Theme::default())?;
    assert_eq!(ui.snapshot()?, "海  \n辺。\n明日\n    ");
    assert_eq!(ui.text_cursor(), Some((0, 3)));
    assert_eq!(draft.text()?, text);
    Ok(())
}

#[test]
fn visual_navigation_uses_drawn_width_and_reports_logical_positions() -> Result<()> {
    let mut draft = TextArea::new("abc defg", 64)?;
    let mut ui = Tidal::new(6, 2)?;
    for (mode, start) in [(Wrap::Word, 4), (Wrap::Glyph, 6), (Wrap::Prose, 4)] {
        draft.set_wrap(Some(mode))?;
        draft.move_to(0, 0, false)?;
        assert_eq!(draft.wrap()?, Some(mode));
        assert_eq!(draft.height_for_width(6, None)?, 2);
        let area = ui.area();
        draft.draw(&mut ui, area, true, Theme::default())?;
        // Measuring another width must not change the presented layout.
        assert_eq!(draft.height_for_width(20, None)?, 1);
        draft.handle(Event::Key {
            key: Key::Down,
            mods: Modifiers::default(),
        })?;
        let state = draft.state()?;
        assert_eq!((state.row, state.column, state.line_count), (0, start, 1));
        assert_eq!(state.selection, start as usize..start as usize);
    }
    assert_eq!(draft.text()?, "abc defg");
    Ok(())
}

#[test]
fn caller_buffers_hold_complete_committed_utf8_or_remain_untouched() -> Result<()> {
    use tidal_kit::Error;
    let text = "海\r\nA";
    let mut draft = TextArea::new(text, 128)?;
    assert_eq!(draft.text_len()?, text.len());
    assert_eq!(draft.selected_text_into(&mut [])?, "");
    draft.select_bytes(5, 0)?;
    let mut storage = [0xff; 10];
    assert_eq!(draft.text_into(&mut storage[..5]), Err(Error::TextArea));
    assert_eq!(
        draft.selected_text_into(&mut storage[..4]),
        Err(Error::TextArea)
    );
    assert_eq!(storage, [0xff; 10]);
    let selected = draft.selected_text_into(&mut storage[..5])?;
    assert_eq!(selected, "海\r\n");
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    assert_eq!(draft.text_len()?, text.len());
    let snapshot = draft.text_into(&mut storage)?;
    assert_eq!(draft.handle(Event::PasteEnd)?, Edited);
    assert_eq!(snapshot, text);
    assert_eq!(storage[text.len()..], [0xff; 4]);
    assert_eq!(draft.text_len()?, 2);
    assert_eq!(draft.text_into(&mut storage[..2])?, "xA");
    draft.set("")?;
    assert_eq!(draft.text_len()?, 0);
    assert_eq!(draft.text_into(&mut [])?, "");
    Ok(())
}

#[test]
fn limits_and_controls_are_atomic() -> Result<()> {
    for max in [0, MAX_TEXT_BYTES + 1, usize::MAX] {
        assert!(TextArea::new("", max).is_err());
    }
    let mut draft = TextArea::new("日", 3)?;
    for bad in ["\0", "\x1b", "\u{85}", "\r", "日本"] {
        assert!(TextArea::new(bad, 3).is_err());
        assert!(draft.set(bad).is_err());
        assert!(draft.insert(bad).is_err());
    }
    assert_eq!(
        draft.handle(Event::Key {
            key: Key::Enter,
            mods: Default::default()
        })?,
        Rejected
    );
    assert_eq!(draft.text()?, "日");
    let mut full = TextArea::new(&"a".repeat(MAX_TEXT_BYTES), MAX_TEXT_BYTES)?;
    assert!(full.insert("b").is_err());
    assert_eq!(full.text()?.len(), MAX_TEXT_BYTES);
    Ok(())
}

#[test]
fn cells_and_selection_bytes_survive_undo() -> Result<()> {
    let original = "a\r\n日e\u{301}";
    let mut draft = TextArea::new(original, original.len())?;
    let end = original.len();
    assert_eq!(
        draft.state()?,
        TextAreaState {
            row: 1,
            column: 3,
            line_count: 2,
            selection: end..end
        }
    );
    assert_eq!(
        draft.handle(Event::Key {
            key: Key::Left,
            mods: Modifiers {
                shift: true,
                ..Default::default()
            }
        })?,
        Moved
    );
    assert_eq!(draft.state()?.selection, 6..end);
    assert!(draft.insert("long").is_err());
    draft.insert("本")?;
    assert_eq!(draft.text()?, "a\r\n日本");
    assert_eq!(draft.handle(ctrl('z'))?, Edited);
    assert_eq!(draft.state()?.selection, 6..end);
    assert_eq!(draft.text()?, original);
    assert_eq!(draft.handle(ctrl('y'))?, Edited);
    draft.set("\tX")?;
    draft.handle(ctrl('z'))?;
    assert_eq!(draft.text()?, "\tX");
    assert_eq!(draft.state()?.selection, 2..2);
    Ok(())
}

#[test]
fn paste_is_one_change_or_none() -> Result<()> {
    let mut draft = TextArea::new("a", 8)?;
    for invalid in [b"\xff".as_slice(), b"\x1b", b"12345678"] {
        draft.handle(Event::PasteBegin)?;
        for &b in invalid {
            draft.handle(Event::PasteByte(b))?;
        }
        assert_eq!(draft.handle(Event::PasteEnd)?, Rejected);
        assert_eq!(draft.text()?, "a");
    }
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    draft.handle(Event::Focus(false))?;
    draft.handle(Event::PasteEnd)?;
    draft.handle(Event::Focus(true))?;
    draft.handle(Event::PasteBegin)?;
    for b in "日\rX".bytes() {
        draft.handle(Event::PasteByte(b))?;
    }
    assert_eq!(draft.text()?, "a");
    assert_eq!(draft.handle(Event::PasteEnd)?, Edited);
    assert_eq!(draft.text()?, "a日\nX");
    draft.handle(ctrl('z'))?;
    assert_eq!(draft.text()?, "a");
    assert_eq!(draft.handle(Event::Unknown([1; 6]))?, Ignored);
    Ok(())
}

#[test]
fn absolute_drag_and_monochrome_resize() -> Result<()> {
    let mut draft = TextArea::new("abc\n日本", 32)?;
    let mut ui = Tidal::new(16, 6)?;
    ui.set_mode(Mode::Mono)?;
    let theme = Theme::default();
    let area = Rect::new(3, 1, 10, 4);
    draft.draw(&mut ui, area, true, theme)?;
    assert!(ui.snapshot()?.contains("   abc"));
    let mouse = |kind, x| Event::Mouse {
        button: Button::Left,
        kind,
        x,
        y: 1,
        mods: Default::default(),
    };
    assert_eq!(draft.handle(mouse(MouseKind::Press, 2))?, Ignored);
    draft.handle(mouse(MouseKind::Press, 3))?;
    draft.handle(mouse(MouseKind::Move, 5))?;
    draft.handle(mouse(MouseKind::Release, 5))?;
    assert_eq!(draft.state()?.selection, 0..2);
    draft.draw(&mut ui, area, true, theme)?;
    let frame = std::str::from_utf8(ui.render()?).unwrap();
    assert!(frame.contains(";7"));
    assert!(!frame.contains("38;") && !frame.contains("48;"));
    for w in [1, 2, 16] {
        ui.resize(w, 2)?;
        let area = ui.area();
        draft.draw(&mut ui, area, true, theme)?;
        assert!(ui
            .snapshot()?
            .lines()
            .all(|s| tidal_kit::measure(s) == Ok(w)));
    }
    assert_eq!(draft.state()?.selection, 0..2);
    Ok(())
}

#[test]
fn complete_paste_replaces_selection_atomically() -> Result<()> {
    let mut draft = TextArea::new("old", 8)?;
    draft.handle(ctrl('a'))?;
    let selected = draft.state()?;
    assert_eq!(selected.selection, 0..3);
    assert_eq!(draft.paste("", false)?, Ignored);
    for (bytes, truncated) in [
        (b"".as_slice(), true),
        (b"valid", true),
        (b"a\xff", false),
        (b"a\x1b", false),
        (b"123456789", false),
    ] {
        assert_eq!(draft.paste(bytes, truncated)?, Rejected);
        assert_eq!(draft.text()?, "old");
        assert_eq!(draft.state()?, selected);
    }
    // Replacement fits exactly after removing the selection.
    assert_eq!(draft.paste("日\rA\r\n\r", false)?, Edited);
    assert_eq!(draft.text()?, "日\nA\r\n\n");
    assert_eq!(draft.paste(b"x", false)?, Rejected);
    assert_eq!(draft.handle(ctrl('z'))?, Edited);
    assert_eq!(draft.text()?, "old");
    assert_eq!(draft.state()?, selected);
    assert_eq!(draft.handle(ctrl('y'))?, Edited);
    assert_eq!(draft.text()?, "日\nA\r\n\n");
    Ok(())
}

#[test]
fn complete_paste_cancels_partial_input_even_on_rejection() -> Result<()> {
    let mut draft = TextArea::new("", MAX_TEXT_BYTES)?;
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    assert_eq!(
        draft.paste(vec![b'z'; MAX_TEXT_BYTES + 1], false)?,
        Rejected
    );
    assert_eq!(draft.handle(Event::PasteEnd)?, Rejected);
    assert_eq!(draft.text()?, "");
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    assert_eq!(draft.paste("ok", false)?, Edited);
    assert_eq!(draft.handle(Event::PasteEnd)?, Rejected);
    assert_eq!(draft.text()?, "ok");
    Ok(())
}

#[test]
fn byte_ranges_and_cell_positions_preserve_crlf_and_whole_glyphs() -> Result<()> {
    let mut draft = TextArea::new("A海\r\n\te\u{301}Z", 32)?;
    draft.select_bytes(6, 5)?;
    let selected = draft.state()?;
    assert_eq!(selected.selection, 4..6);
    assert_eq!((selected.row, selected.column), (0, 3));
    assert_eq!(draft.selected_text()?, "\r\n");
    let overflow = 1usize.checked_shl(32).unwrap_or(usize::MAX);
    for bad in [2, 9, 12, overflow] {
        assert!(draft.select_bytes(bad, 0).is_err());
        assert!(draft.select_bytes(0, bad).is_err());
        assert_eq!(draft.state()?, selected);
    }
    draft.select_bytes(5, 5)?;
    assert_eq!(draft.state()?.selection, 4..4);
    assert_eq!(draft.selected_text()?, "");
    draft.select_bytes(7, 8)?;
    assert_eq!(draft.selected_text()?, "e\u{301}");
    draft.move_to(1, 2, false)?; // Inside a tab.
    assert_eq!(draft.state()?.selection, 6..6);
    draft.move_to(0, 2, true)?; // Inside a wide glyph.
    assert_eq!(draft.selected_text()?, "海\r\n");
    assert_eq!(draft.state()?.column, 1);
    draft.move_to(overflow, overflow, true)?;
    assert_eq!(draft.selected_text()?, "\te\u{301}Z");
    assert_eq!(draft.state()?.selection, 6..11);
    Ok(())
}

#[test]
fn find_replace_and_undo_restore_the_original_match() -> Result<()> {
    let mut draft = TextArea::new("海\r\nTemperature: 20 K", 64)?;
    let hit = tidal_kit::find(draft.text()?, "k")?.unwrap();
    draft.select_bytes(hit.start, hit.end)?;
    assert_eq!(draft.selected_text()?, "K");
    draft.insert("K")?;
    assert_eq!(draft.text()?, "海\r\nTemperature: 20 K");
    assert_eq!(draft.handle(ctrl('z'))?, Edited);
    assert_eq!(draft.state()?.selection, hit);
    assert_eq!(draft.selected_text()?, "K");
    Ok(())
}

#[test]
fn only_successful_repositioning_interrupts_a_paste() -> Result<()> {
    let mut draft = TextArea::new("海", 32)?;
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'!'))?;
    assert!(draft.select_bytes(0, 1).is_err());
    assert_eq!(draft.handle(Event::PasteEnd)?, Edited);
    for use_cells in [false, true] {
        draft.handle(Event::PasteBegin)?;
        draft.handle(Event::PasteByte(b'x'))?;
        if use_cells {
            draft.move_to(0, 2, false)?;
        } else {
            draft.select_bytes(0, 3)?;
        }
        assert_eq!(draft.handle(Event::PasteEnd)?, Rejected);
        assert_eq!(draft.text()?, "海!");
    }
    Ok(())
}

#[test]
fn completing_a_save_does_not_hide_later_edits() -> Result<()> {
    let mut draft = TextArea::new("a", 32)?;
    assert!(!draft.modified()?);
    draft.insert("b")?;
    let (pending, text) = (draft.revision()?, draft.text()?);
    assert!(draft.modified()?);
    draft.insert("c")?;
    let latest = draft.revision()?;
    assert_ne!(latest, pending);
    draft.mark_saved(pending)?;
    assert!(draft.modified()?);
    assert_eq!(draft.handle(ctrl('z'))?, Edited);
    assert_eq!(draft.text()?, text);
    assert_eq!(draft.revision()?, pending);
    assert!(!draft.modified()?);
    assert_eq!(draft.handle(ctrl('y'))?, Edited);
    assert_eq!(draft.revision()?, latest);
    assert!(draft.modified()?);
    draft.mark_saved(latest)?;
    assert!(!draft.modified()?);
    Ok(())
}

#[test]
fn only_a_successful_set_invalidates_prior_tokens() -> Result<()> {
    let mut draft = TextArea::new("", 8)?;
    draft.insert("same")?;
    let old = draft.revision()?;
    assert!(draft.set("too long!").is_err());
    assert_eq!(draft.revision()?, old);
    assert!(draft.modified()?);
    draft.mark_saved(old)?;
    draft.set("same")?;
    assert_ne!(draft.revision()?, old);
    for token in [0, old, u64::MAX] {
        assert_eq!(draft.mark_saved(token), Err(tidal_kit::Error::TextArea));
        assert!(!draft.modified()?);
    }
    Ok(())
}

#[test]
fn search_moves_in_either_direction_and_preserves_glyphs() -> Result<()> {
    use tidal_kit::SearchOptions;
    let mut draft = TextArea::new("Ke\u{301}\r\nke 👩‍💻", 64)?;
    let first = draft.revision()?;
    let exact = SearchOptions::default();
    let back = SearchOptions {
        backward: true,
        ignore_case: true,
        ..exact
    };
    assert!(!draft.find(
        "ke",
        SearchOptions {
            no_wrap: true,
            ..exact
        }
    )?);
    assert!(draft.find("ke", exact)?);
    assert_eq!(draft.state()?.selection, 8..10);
    assert!(draft.find("ke", back)?);
    assert_eq!(draft.state()?.column, 0);
    assert_eq!(draft.selected_text()?, "Ke\u{301}");
    let hit = draft.state()?;
    assert!(!draft.find(
        "ke",
        SearchOptions {
            no_wrap: true,
            ..back
        }
    )?);
    assert!(!draft.find("", exact)?);
    assert_eq!(
        draft.find(&"海".repeat(171), exact),
        Err(tidal_kit::Error::TextArea)
    );
    assert_eq!(draft.state()?, hit);
    assert!(draft.find("ke", back)?);
    assert_eq!(draft.state()?.selection, 8..10);
    assert!(draft.find("💻", exact)?);
    assert_eq!(draft.selected_text()?, "👩‍💻");
    assert!(draft.find("\n", exact)?);
    assert_eq!(draft.selected_text()?, "\r\n");
    assert_eq!(draft.revision()?, first);
    assert!(!draft.modified()?);
    Ok(())
}

#[test]
fn only_a_hit_cancels_pending_paste() -> Result<()> {
    let mut draft = TextArea::new(&"a".repeat(512), 1024)?;
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    assert!(!draft.find("missing", Default::default())?);
    assert_eq!(draft.handle(Event::PasteEnd)?, Edited);
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    assert!(draft.find(&"a".repeat(512), Default::default())?);
    assert_eq!(draft.handle(Event::PasteEnd)?, Rejected);
    assert_eq!(draft.state()?.selection, 0..512);
    Ok(())
}

#[test]
fn abandoning_paste_keeps_selection_checkpoint_and_undo() -> Result<()> {
    let mut draft = TextArea::new("海", 64)?;
    draft.insert("岸")?;
    draft.select_bytes(3, 0)?;
    let revision = draft.revision()?;
    let state = draft.state()?;
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    draft.cancel_paste();
    draft.cancel_paste();
    assert_eq!(draft.handle(Event::PasteEnd)?, Rejected);
    assert_eq!(draft.text()?, "海岸");
    assert_eq!(draft.state()?, state);
    assert_eq!(draft.revision()?, revision);
    assert_eq!(draft.handle(ctrl('z'))?, Edited);
    assert_eq!(draft.text()?, "海");
    assert!(!draft.modified()?);
    Ok(())
}

#[test]
fn submission_tracks_input_before_redraw() -> Result<()> {
    use tidal_kit::SubmissionState;
    let mut draft = TextArea::new("", 6)?;
    assert_eq!(draft.submission()?.as_deref(), Some(""));
    assert!(!draft.acknowledge_rejection());
    draft.insert("海\r\n")?;
    let revision = draft.revision()?;
    assert!(draft.insert("xx").is_err());
    assert_eq!(draft.submission_state(), SubmissionState::Ready);
    draft.handle(Event::PasteBegin)?;
    draft.handle(Event::PasteByte(b'x'))?;
    assert!(!draft.acknowledge_rejection());
    assert_eq!(draft.submission_state(), SubmissionState::PendingPaste);
    assert!(!draft.can_submit());
    assert_eq!(draft.submission()?, None);
    draft.cancel_paste();
    assert_eq!(draft.submission_state(), SubmissionState::Rejected);
    assert_eq!(draft.text()?, "海\r\n");
    assert_eq!(draft.submission()?, None);
    assert!(draft.acknowledge_rejection());
    assert!(!draft.acknowledge_rejection());
    assert_eq!(draft.revision()?, revision);
    assert!(draft.modified()?);
    assert_eq!(draft.submission()?.as_deref(), Some("海\r\n"));
    assert_eq!(draft.paste("xx", false)?, Rejected);
    draft.mark_saved(revision)?;
    draft.insert("")?;
    assert_eq!(draft.paste("", false)?, Ignored);
    assert!(!draft.can_submit());
    assert_eq!(draft.submission()?, None);
    draft.insert("!")?;
    assert_eq!(draft.submission()?.as_deref(), Some("海\r\n!"));
    assert_eq!(draft.paste("!", false)?, Rejected);
    draft.set("")?;
    assert!(draft.can_submit());
    assert_eq!(draft.submission()?.as_deref(), Some(""));
    Ok(())
}
