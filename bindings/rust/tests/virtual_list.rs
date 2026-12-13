use tidal_kit::{
    Align, Button, Error, Event, Key, Modifiers, MouseKind, Rect, Result, Theme, Tidal, VirtualList,
};

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Modifiers::default(),
    }
}

fn press(button: Button, x: u32, y: u32) -> Event {
    Event::Mouse {
        button,
        kind: MouseKind::Press,
        x,
        y,
        mods: Modifiers::default(),
    }
}

fn blank(_: &mut Tidal, _: Rect, _: usize, _: bool) -> Result<()> {
    Ok(())
}

#[test]
fn clipped_paint_visits_only_visible_rows_and_stops_on_error() -> Result<()> {
    let mut ui = Tidal::new(7, 5)?;
    let mut list = VirtualList::new(100_000);
    assert_eq!(list.visible(), 0..0);
    assert!(list.handle(key(Key::End)));
    let area = Rect::new(4, 2, 80, 12);
    let mut count = 0;
    list.draw(&mut ui, area, |ui, row, i, selected| {
        assert_eq!(row, Rect::new(4, 2 + count, 3, 1));
        assert_eq!(i, 99_997 + count as usize);
        assert_eq!(selected, i == 99_999);
        count += 1;
        ui.label(row, "日本語", Align::Left, Theme::default())
    })?;
    assert_eq!(count, 3);
    assert_eq!(ui.snapshot()?.lines().last(), Some("    日…"));
    let mut visited = Vec::new();
    let result = list.draw(&mut ui, area, |_, _, index, _| {
        visited.push(index);
        if index == 99_998 {
            Err(Error::Render)
        } else {
            Ok(())
        }
    });
    assert_eq!(result, Err(Error::Render));
    assert_eq!(visited, [99_997, 99_998]);
    Ok(())
}

#[test]
fn clamp_resize_empty_and_refill() -> Result<()> {
    let mut ui = Tidal::new(10, 8)?;
    let mut list = VirtualList::new(usize::MAX);
    assert!(list.select(usize::MAX));
    assert!(!list.handle(key(Key::PageDown)));
    assert!(!list.handle(key(Key::Down)));
    let area = ui.area();
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.visible(), usize::MAX - 8..usize::MAX);
    assert!(!list.handle(press(Button::WheelDown, 0, 0)));
    list.set_len(10);
    assert_eq!(list.selected(), Some(9));
    assert_eq!(list.visible(), 2..10);
    ui.resize(1, 1)?;
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.visible(), 9..10);
    for hidden in [Rect::new(1, 0, 1, 8), Rect::new(0, 1, 1, 8)] {
        list.draw(&mut ui, hidden, |_, _, _, _| panic!())?;
        assert_eq!(list.visible(), 0..0);
        assert!(!list.handle(press(Button::WheelUp, 0, 0)));
    }
    assert!(list.handle(key(Key::PageUp)));
    ui.resize(10, 8)?;
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.visible(), 2..10);
    assert_eq!(list.selected(), Some(8));
    list.set_len(0);
    assert!(list.is_empty());
    assert_eq!(list.selected(), None);
    assert!(!list.handle(key(Key::End)));
    list.draw(&mut ui, area, |_, _, _, _| panic!())?;
    list.set_len(4);
    assert_eq!(list.selected(), Some(0));
    assert_eq!(list.visible(), 0..4);
    Ok(())
}

#[test]
fn unmodified_navigation_and_pointer_bounds() -> Result<()> {
    let mut ui = Tidal::new(20, 10)?;
    let mut list = VirtualList::new(100);
    list.draw(&mut ui, Rect::new(2, 3, 5, 4), blank)?;
    for (k, index) in [
        (Key::PageDown, 4),
        (Key::PageUp, 0),
        (Key::End, 99),
        (Key::Up, 98),
        (Key::Home, 0),
        (Key::Down, 1),
    ] {
        assert!(list.handle(key(k)));
        assert_eq!(list.selected(), Some(index));
        assert!(list.visible().contains(&index));
    }
    assert!(list.handle(press(Button::WheelDown, 6, 6)));
    assert_eq!(list.selected(), Some(4));
    assert!(list.handle(press(Button::Left, 2, 4)));
    // The wheel moved the pending viewport, but the user still saw index 1.
    assert_eq!(list.selected(), Some(1));
    for event in [
        press(Button::Left, 1, 4),
        press(Button::Left, 7, 4),
        press(Button::WheelUp, 2, 2),
        press(Button::WheelDown, 2, 7),
        press(Button::Right, 3, 3),
        Event::Mouse {
            button: Button::Left,
            kind: MouseKind::Release,
            x: 2,
            y: 3,
            mods: Modifiers::default(),
        },
        Event::Key {
            key: Key::Down,
            mods: Modifiers {
                ctrl: true,
                ..Modifiers::default()
            },
        },
        Event::PasteBegin,
        Event::PasteByte(b'\r'),
        Event::PasteEnd,
    ] {
        assert!(!list.handle(event));
    }
    assert!(list.handle(press(Button::WheelUp, 2, 3)));
    assert_eq!(list.selected(), Some(0));
    list.set_len(2);
    assert!(!list.handle(press(Button::Left, 2, 5)));
    assert_eq!(list.selected(), Some(0));
    Ok(())
}

#[test]
fn click_uses_only_completed_paint() -> Result<()> {
    let mut ui = Tidal::new(20, 3)?;
    let area = ui.area();
    let mut list = VirtualList::new(100);
    list.draw(&mut ui, area, blank)?;
    assert!(list.handle(key(Key::End)));
    assert_eq!(list.visible(), 97..100);
    assert!(list.handle(press(Button::Left, 0, 0)));
    assert_eq!(list.selected(), Some(0));
    list.set_len(100);
    assert!(!list.handle(press(Button::Left, 0, 1)));
    list.draw(&mut ui, area, blank)?;
    assert!(list
        .draw(&mut ui, area, |_, _, _, _| Err(Error::Render))
        .is_err());
    assert!(!list.handle(press(Button::Left, 0, 1)));
    Ok(())
}
