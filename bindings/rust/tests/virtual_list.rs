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

#[test]
fn activation_requires_a_completed_draw_with_room_for_rows() -> Result<()> {
    let mut ui = Tidal::new(5, 2)?;
    let mut list = VirtualList::new(usize::MAX);
    list.select(usize::MAX);
    assert_eq!(list.selected(), Some(usize::MAX - 1));
    assert_eq!(list.activation_index(), None);
    let area = ui.area();
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.activation_index(), list.selected());
    assert!(list
        .draw(&mut ui, area, |_, _, _, last| {
            if last {
                Err(Error::Render)
            } else {
                Ok(())
            }
        })
        .is_err());
    assert_eq!(list.activation_index(), None);
    list.set_len(10);
    assert_eq!(list.activation_index(), None);
    for hidden in [Rect::new(5, 0, 5, 1), Rect::new(0, 2, 5, 2)] {
        list.draw(&mut ui, area, blank)?;
        assert_eq!(list.activation_index(), Some(9));
        list.draw(&mut ui, hidden, blank)?;
        assert_eq!(list.activation_index(), None);
        assert_eq!(list.selected(), Some(9));
    }
    Ok(())
}

#[test]
fn only_a_plain_left_press_in_the_stale_viewport_blocks_activation() -> Result<()> {
    let mut ui = Tidal::new(5, 5)?;
    let area = Rect::new(2, 2, 10, 10);
    let mut list = VirtualList::new(5);
    list.draw(&mut ui, area, blank)?;
    list.set_len(5); // Reordered without changing the count.
    let mut shifted = press(Button::Left, 3, 3);
    if let Event::Mouse { ref mut mods, .. } = shifted {
        mods.shift = true;
    }
    for event in [
        shifted,
        press(Button::Left, 1, 3),
        press(Button::Left, 5, 2),
        press(Button::Left, 2, 5),
        press(Button::Right, 2, 2),
        press(Button::WheelDown, 2, 2),
    ] {
        assert!(!list.handle(event));
        assert_eq!(list.activation_index(), Some(0));
    }
    assert!(!list.handle(press(Button::Left, 2, 2)));
    assert_eq!(list.activation_index(), None);
    assert!(list.handle(key(Key::Down)));
    list.set_len(6);
    assert_eq!(list.selected(), Some(1));
    assert_eq!(list.activation_index(), None);
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.activation_index(), Some(1));
    assert!(list.handle(key(Key::End)));
    assert_eq!(list.activation_index(), Some(5));
    assert!(list.handle(press(Button::Left, 4, 4)));
    assert_eq!(list.activation_index(), Some(2)); // What was painted, before End.
    Ok(())
}

#[test]
fn empty_results_distinguish_a_fresh_and_stale_viewport() -> Result<()> {
    let mut ui = Tidal::new(5, 3)?;
    let area = ui.area();
    let mut list = VirtualList::default();
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.activation_index(), None);
    assert!(!list.handle(press(Button::Left, 0, 0)));
    list.set_len(5);
    assert!(list.handle(key(Key::Down)));
    assert_eq!(list.activation_index(), Some(1));
    list.set_len(0);
    assert!(!list.handle(press(Button::Left, 0, 0)));
    list.set_len(5);
    assert_eq!(list.activation_index(), None);
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.activation_index(), Some(0));
    Ok(())
}
