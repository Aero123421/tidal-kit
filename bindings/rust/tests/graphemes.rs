use tidal_kit::{
    graphemes, measure, EditResult, Error, Event, Field, FieldResult, Key, Modifiers, Result,
    TextArea, MAX_TEXT_BYTES,
};

const MARKS: &str = "e\u{301}\u{302}\u{303}\u{304}\u{305}";

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Default::default(),
    }
}

#[test]
fn iteration_borrows_original_slices_in_both_directions() -> Result<()> {
    let expected = ["क्षि", "का", MARKS, "\r\n", "👩🏻‍❤️‍💋‍👨🏾", "🇯🇵", "海"];
    let text = expected.concat();
    let mut units = graphemes(&text)?;
    assert_eq!(units.len(), expected.len());
    let first = units.next().unwrap();
    assert_eq!(first.as_ptr(), text.as_ptr());
    assert_eq!(units.next_back(), Some("海"));
    assert_eq!(units.next(), Some("का"));
    assert_eq!(units.next_back(), Some("🇯🇵"));
    assert_eq!(units.len(), 3);
    assert_eq!(units.next(), Some(MARKS));
    assert_eq!(units.next_back(), Some(expected[4]));
    assert_eq!(units.next_back(), Some("\r\n"));
    assert_eq!(units.next(), None);
    assert_eq!(units.next_back(), None);
    drop(units);
    assert_eq!(first, "क्षि");
    assert_eq!(graphemes(&text)?.collect::<String>(), text);
    assert_eq!(graphemes("海")?.count(), 1);
    assert_eq!(measure("海")?, 2);
    Ok(())
}

#[test]
fn iteration_handles_empty_control_and_byte_limit_cases() -> Result<()> {
    assert_eq!(graphemes("")?.len(), 0);
    assert_eq!(graphemes("a\0\n")?.collect::<Vec<_>>(), ["a", "\0", "\n"]);
    let mut text = "a".repeat(MAX_TEXT_BYTES);
    assert_eq!(graphemes(&text)?.len(), MAX_TEXT_BYTES);
    text.push('x');
    assert!(matches!(graphemes(&text), Err(Error::TextTooLong)));
    Ok(())
}

#[test]
fn field_selection_and_deletion_never_split_a_cluster() -> Result<()> {
    for unit in ["क्षि", "का", MARKS, "👩🏾‍💻"] {
        let text = format!("a{unit}");
        let mut field = Field::new(&text, 128)?;
        let inside = 1 + unit.chars().next().unwrap().len_utf8();
        field.select_bytes(inside, inside)?;
        assert_eq!(field.state()?.cursor, 1);
        field.select_bytes(text.len(), inside)?;
        assert_eq!(field.selected_text()?, unit);
        field.handle(key(Key::Right))?;
        assert_eq!(field.state()?.cursor, text.len());
        assert_eq!(field.handle(key(Key::Backspace))?, FieldResult::Edited);
        assert_eq!(field.text()?, "a");
        assert_eq!(field.insert(unit)?, FieldResult::Edited);
        field.handle(key(Key::Left))?;
        assert_eq!(field.state()?.cursor, 1);
        field.handle(key(Key::Delete))?;
        assert_eq!(field.text()?, "a");
    }
    Ok(())
}

#[test]
fn multiline_selection_deletion_and_undo_include_crlf_and_spacing_signs() -> Result<()> {
    let mut draft = TextArea::new("", 256)?;
    for unit in ["क्षि", "का", MARKS, "\r\n", "👩🏾‍💻"] {
        let text = format!("a{unit}");
        draft.set(&text)?;
        let inside = 1 + unit.chars().next().unwrap().len_utf8();
        draft.select_bytes(inside, text.len())?;
        assert_eq!(draft.selected_text()?, unit);
        draft.select_bytes(text.len(), text.len())?;
        assert_eq!(draft.handle(key(Key::Backspace))?, EditResult::Edited);
        assert_eq!(draft.text()?, "a");
        draft.handle(Event::Key {
            key: Key::Character('z'),
            mods: Modifiers {
                ctrl: true,
                ..Default::default()
            },
        })?;
        assert_eq!(draft.text()?, text);
        draft.handle(key(Key::Left))?;
        assert_eq!(draft.state()?.selection, 1..1);
        draft.handle(key(Key::Delete))?;
        assert_eq!(draft.text()?, "a");
    }
    draft.set("xक्षि")?;
    assert!(draft.find("ि", Default::default())?);
    assert_eq!(draft.selected_text()?, "क्षि");
    draft.move_to(0, 2, false)?;
    assert_eq!(draft.state()?.selection, 1..1);
    Ok(())
}
