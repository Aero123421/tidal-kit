use std::io::{self, Write};
use tidal_kit::{
    Attrs, Button, DesignPart, DesignState, DesignSystem, EditResult, Event, Key, Modifiers,
    MouseKind, Rect, StylePatch, SubmissionState, TextArea, Theme, Tidal, Wrap,
};

type Result = std::result::Result<(), Box<dyn std::error::Error>>;

fn submission(out: &mut impl Write, draft: &TextArea) -> Result {
    if let Some(text) = draft.submission()? {
        assert_eq!(draft.submission_state(), SubmissionState::Ready);
        write!(out, "ready:{text}\0")?;
    } else {
        assert_eq!(draft.submission_state(), SubmissionState::Rejected);
        out.write_all(b"blocked\0")?;
    }
    Ok(())
}

fn frame(out: &mut impl Write, ui: &mut Tidal, draft: &mut TextArea, area: Rect) -> Result {
    submission(out, draft)?;
    draft.draw(ui, area, true, Theme::default())?;
    let s = draft.state()?;
    let (x, y) = ui.text_cursor().expect("focused editor has a caret");
    write!(
        out,
        "{},{},{},{},{},{x},{y}\0{}\0{}\0",
        s.row,
        s.column,
        s.line_count,
        s.selection.start,
        s.selection.end,
        draft.text()?,
        ui.snapshot()?
    )?;
    out.write_all(ui.render()?)?;
    out.write_all(&[0])?;
    assert!(ui.render()?.is_empty());
    Ok(())
}

fn main() -> Result {
    let mut out = io::stdout().lock();
    let mut ui = Tidal::new(16, 5)?;
    let mut draft = TextArea::new("a海\r\n東京　大阪", 64)?;
    let area = Rect::new(2, 1, 12, 3);
    let ctrl = |key, shift| Event::Key {
        key,
        mods: Modifiers {
            ctrl: true,
            shift,
            ..Default::default()
        },
    };

    draft.handle(ctrl(Key::Left, true))?;
    assert_eq!(draft.paste("bad", true)?, EditResult::Rejected);
    frame(&mut out, &mut ui, &mut draft, area)?;

    assert_eq!(
        draft.paste("🚢\re\u{301}\t42\r\nFin", false)?,
        EditResult::Edited
    );
    frame(&mut out, &mut ui, &mut draft, area)?;

    for shift in [false, true] {
        assert_eq!(
            draft.handle(ctrl(Key::Character('z'), shift))?,
            EditResult::Edited
        );
        frame(&mut out, &mut ui, &mut draft, area)?;
    }

    draft.set("abc\nabcdefghij")?;
    let area = Rect::new(2, 1, 5, 2);
    for kind in [MouseKind::Press, MouseKind::Release] {
        draft.draw(&mut ui, area, true, Theme::default())?;
        draft.handle(Event::Mouse {
            button: Button::Left,
            kind,
            x: 2,
            y: 1,
            mods: Default::default(),
        })?;
    }
    draft.insert("Y")?;
    frame(&mut out, &mut ui, &mut draft, area)?;

    draft.set("a海\r\ne\u{301}\t東京")?;
    let hit = tidal_kit::find(draft.text()?, "E")?.unwrap();
    draft.select_bytes(hit.end, hit.start)?;
    assert_eq!(draft.selected_text()?, "e\u{301}");
    frame(&mut out, &mut ui, &mut draft, area)?;
    draft.move_to(0, 2, true)?;
    frame(&mut out, &mut ui, &mut draft, area)?;

    draft.set("ks\n海Kſ\nkS")?;
    for _ in 0..2 {
        assert!(draft.find(
            "ks",
            tidal_kit::SearchOptions {
                backward: true,
                ignore_case: true,
                ..Default::default()
            }
        )?);
    }
    assert!(!draft.modified()?);
    frame(&mut out, &mut ui, &mut draft, area)?;
    draft.insert("A")?;
    let writing = draft.revision()?;
    draft.insert("B")?;
    draft.mark_saved(writing)?;
    assert!(draft.modified()?);
    frame(&mut out, &mut ui, &mut draft, area)?;
    draft.handle(ctrl(Key::Character('z'), false))?;
    assert!(!draft.modified()? && draft.revision()? == writing);
    frame(&mut out, &mut ui, &mut draft, area)?;

    let wrapped = Rect::new(2, 1, 6, 3);
    let full = Rect::new(2, 1, 12, 3);
    assert_eq!(draft.wrap()?, None);
    draft.set_wrap(Some(Wrap::Word))?;
    draft.set("abc defg\r\n海\tZ")?;
    let saved = draft.revision()?;
    draft.select_bytes(13, 5)?;
    assert_eq!(draft.wrap()?, Some(Wrap::Word));
    assert_eq!(draft.height_for_width(6, None)?, 3);
    assert_eq!(draft.height_for_width(0, None)?, 0);
    assert_eq!(draft.height_for_width(6, Some(0))?, 0);
    assert_eq!(draft.height_for_width(6, Some(2))?, 2);
    frame(&mut out, &mut ui, &mut draft, wrapped)?;
    assert_eq!(draft.height_for_width(12, None)?, 2);
    let extend = |key| Event::Key {
        key,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    };
    draft.handle(extend(Key::Up))?;
    frame(&mut out, &mut ui, &mut draft, wrapped)?;
    draft.set_wrap(Some(Wrap::Glyph))?;
    frame(&mut out, &mut ui, &mut draft, wrapped)?;
    draft.handle(extend(Key::Down))?;
    frame(&mut out, &mut ui, &mut draft, wrapped)?;
    frame(&mut out, &mut ui, &mut draft, full)?;
    draft.set_wrap(None)?;
    assert_eq!(draft.height_for_width(6, None)?, 2);
    assert!(!draft.modified()? && draft.revision()? == saved);

    let text = "a\r\n\u{1faea}क्षि";
    draft.set(text)?;
    for (key, shift) in [(Key::Left, true), (Key::Delete, false)] {
        draft.handle(Event::Key {
            key,
            mods: Modifiers {
                shift,
                ..Default::default()
            },
        })?;
        frame(&mut out, &mut ui, &mut draft, full)?;
    }

    let prose = Rect::new(2, 1, 4, 3);
    draft.set_wrap(Some(Wrap::Prose))?;
    draft.set("海か\u{3099}。明日")?;
    assert_eq!(draft.wrap()?, Some(Wrap::Prose));
    assert_eq!(draft.height_for_width(4, None)?, 4);
    draft.select_bytes(9, 9)?;
    draft.handle(extend(Key::Left))?;
    frame(&mut out, &mut ui, &mut draft, prose)?;
    draft.handle(Event::Key {
        key: Key::Delete,
        mods: Modifiers::default(),
    })?;
    frame(&mut out, &mut ui, &mut draft, prose)?;

    let revision = draft.revision()?;
    assert_eq!(draft.paste("bad", true)?, EditResult::Rejected);
    submission(&mut out, &draft)?;
    draft.move_to(0, 0, false)?;
    submission(&mut out, &draft)?;
    assert_eq!(draft.paste("", false)?, EditResult::Ignored);
    submission(&mut out, &draft)?;
    assert!(draft.acknowledge_rejection() && !draft.acknowledge_rejection());
    assert!(draft.revision()? == revision && draft.modified()?);
    submission(&mut out, &draft)?;
    draft.set("")?;
    submission(&mut out, &draft)?;

    for cluster in tidal_kit::graphemes(text)? {
        write!(out, "{cluster}\0")?;
    }

    draft.set("OK\n下書")?;
    draft.handle(extend(Key::Left))?;
    let sys = DesignSystem {
        styles: &[(
            DesignPart::Field,
            StylePatch {
                bg: Some(0x335577),
                opacity: 128,
                add: Attrs::UNDERLINE,
                ..Default::default()
            },
        )],
        ..Default::default()
    };
    let focus = DesignState::FOCUSED;
    for state in [focus, focus | DesignState::DISABLED, focus] {
        draft.draw_styled(&mut ui, full, state, &sys)?;
        out.write_all(ui.render()?)?;
        out.write_all(&[0])?;
        assert!(ui.render()?.is_empty());
    }
    Ok(())
}
