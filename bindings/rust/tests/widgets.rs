use tidal_kit::{
    Align, Button, Error, Event, Key, MouseKind, PickResult, Picker, Rect, Result, TerminalOptions,
    Theme, Tidal, Track::*,
};

fn key(k: Key) -> Event {
    Event::Key {
        key: k,
        mods: Default::default(),
    }
}

#[test]
fn layout_clips_absolute_child_rectangles() -> Result<()> {
    let mut ui = Tidal::new(40, 12)?;
    let theme = Theme::default();
    let [top, body, foot] = ui.rows(ui.area(), 0, [Fixed(1), Flex(1), Fixed(1)])?;
    assert_eq!(foot, Rect::new(0, 11, 40, 1));
    ui.label(top, "Projects", Align::Center, theme)?;
    let [nav, detail] = ui.columns(body, 1, [Percent(40), Flex(1)])?;
    assert_eq!(nav, Rect::new(0, 1, 15, 10));
    let inside = ui.titled_panel(detail, "Details", theme)?;
    assert_eq!(inside, Rect::new(17, 2, 22, 8));
    assert!(ui.markdown(inside, "# New\n\n選択", 0, theme)? > 0);
    assert_eq!(ui.paragraph(nav, "line\nline", theme)?, 2);
    ui.button(foot, "Enter", true, theme)?;
    let image = ui.snapshot()?;
    assert!(image.contains("選択") && image.contains("Projects") && image.contains("Enter"));
    assert!(image.lines().all(|line| tidal_kit::measure(line) == Ok(40)));
    let [a, b] = ui.columns(
        Rect::new(30, 10, u32::MAX, u32::MAX),
        0,
        [Fixed(3), Flex(1)],
    )?;
    assert_eq!(a, Rect::new(30, 10, 3, 2));
    assert_eq!(b, Rect::new(33, 10, 7, 2));
    assert_eq!(ui.rows(body, 0, [Percent(101)]), Err(Error::InvalidLayout));
    assert_eq!(ui.rows(body, 0, [Flex(1); 65]), Err(Error::InvalidLayout));
    assert_eq!(ui.rows(body, 0, []), Err(Error::InvalidLayout));
    assert_eq!(ui.snapshot()?, image);
    Ok(())
}

#[test]
fn paste_identity_capture_and_resize() -> Result<()> {
    let mut p = Picker::new(&[String::from("Build"), "日本語".into(), "日本語".into()])?;
    let mut ui = Tidal::new(34, 8)?;
    assert_eq!(p.handle(Event::PasteBegin), PickResult::Ignored);
    for &b in "日".as_bytes() {
        p.handle(Event::PasteByte(b));
    }
    assert_eq!(p.query(), "");
    assert_eq!(p.handle(Event::PasteEnd), PickResult::Changed);
    assert_eq!(p.query(), "日");
    assert_eq!(p.count(), 2);
    let draw = |p: &mut Picker, ui: &mut Tidal| {
        let area = ui.titled_panel(ui.area(), "Filter", Theme::default())?;
        p.draw(ui, area, true, Theme::default())
    };
    draw(&mut p, &mut ui)?;
    assert_eq!(p.selected(), Some(1));
    assert_eq!(
        p.handle(Event::Mouse {
            button: Button::Left,
            kind: MouseKind::Press,
            x: 4,
            y: 3,
            mods: Default::default()
        }),
        PickResult::Changed
    );
    assert_eq!(p.selected(), Some(2));
    for (w, h) in [(1, 1), (3, 1), (4, 2), (34, 8)] {
        ui.resize(w, h)?;
        draw(&mut p, &mut ui)?;
        assert_eq!(p.selected(), Some(2));
    }
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Chosen(2));
    assert_eq!(p.handle(key(Key::Escape)), PickResult::Cancelled);
    assert_eq!(
        p.handle(Event::Unknown([1, 1, 0, 0, 0, 0])),
        PickResult::Ignored
    );
    assert_eq!(p.handle(key(Key::Function(0))), PickResult::Ignored);
    p.reset();
    assert_eq!(p.count(), 3);
    assert_eq!(p.query(), "");
    assert_eq!(p.selected(), Some(0));
    Ok(())
}

#[test]
fn rejected_paste_is_atomic_and_large_lists_have_stable_indices() -> Result<()> {
    let mut items = Vec::new();
    for i in 0..100_000 {
        items.push(format!("job-{i:05}"));
    }
    let mut p = Picker::new(&items)?;
    drop(items);
    assert_eq!(p.count(), 100_000);
    p.handle(Event::PasteBegin);
    for b in b"99999" {
        p.handle(Event::PasteByte(*b));
    }
    assert_eq!(p.handle(Event::PasteEnd), PickResult::Changed);
    assert_eq!(p.selected(), Some(99_999));
    for invalid in [vec![0xff], vec![b'x'; 1025], vec![b'\n']] {
        p.handle(Event::PasteBegin);
        for b in invalid {
            p.handle(Event::PasteByte(b));
        }
        assert_eq!(p.handle(Event::PasteEnd), PickResult::Rejected);
        assert_eq!(p.handle(key(Key::Enter)), PickResult::Rejected);
        assert_eq!(p.query(), "99999");
        assert_eq!(p.selected(), Some(99_999));
    }
    Ok(())
}

#[test]
fn validation_and_empty_results_are_deterministic() -> Result<()> {
    assert!(matches!(
        Picker::new(&["bad\0value"]),
        Err(Error::InvalidLabels)
    ));
    assert!(matches!(
        Picker::new(&vec![""; 131073]),
        Err(Error::InvalidLabels)
    ));
    let mut p = Picker::new(&[] as &[&str])?;
    assert_eq!(p.selected(), None);
    assert_eq!(p.handle(key(Key::Enter)), PickResult::Ignored);
    let mut ui = Tidal::new(25, 4)?;
    p.draw(&mut ui, Rect::new(0, 0, 25, 4), false, Theme::default())?;
    assert!(ui.snapshot()?.contains("No matches"));
    assert_eq!(
        tidal_kit::pick_with_options(
            &["x"],
            TerminalOptions {
                inline_rows: 8193,
                ..TerminalOptions::default()
            }
        ),
        Err(Error::InvalidTerminalOptions)
    );
    Ok(())
}
