use tidal_kit::{
    Align, Button, Error, Event, Key, Modifiers, MouseKind, Rect, Result, Theme, Tidal,
    TileOptions, Tiles, VirtualList,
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

#[test]
fn tile_rectangles_and_hits_agree_in_uneven_nested_bounds() -> Result<()> {
    let area = Rect::new(3, 2, 12, 6);
    let options = TileOptions {
        gap_x: 1,
        gap_y: 1,
        first: 7,
        ..TileOptions::new(3, 2)
    };
    let tiles = Tiles::new(area, 14, options)?;
    assert_eq!((tiles.area(), tiles.count()), (area, 14));
    assert_eq!((tiles.columns(), tiles.rows()), (3, 2));
    assert_eq!((tiles.gap_x(), tiles.gap_y()), (1, 1));
    assert_eq!(tiles.visible(), 6..12);
    assert_eq!(tiles.rect(6), Some(Rect::new(3, 2, 3, 2)));
    assert_eq!(tiles.rect(11), Some(Rect::new(11, 5, 4, 3)));
    assert_eq!(tiles.rect(5), None);
    assert_eq!(tiles.rect(12), None);
    for y in 0..10 {
        for x in 0..18 {
            let expected = tiles.visible().find(|&i| {
                let r = tiles.rect(i).unwrap();
                (r.x..r.x + r.w).contains(&x) && (r.y..r.y + r.h).contains(&y)
            });
            assert_eq!(tiles.hit(x, y), expected);
        }
    }
    let resized = Tiles::new(
        Rect::new(3, 2, 15, 6),
        14,
        TileOptions {
            first: tiles.first(),
            ..options
        },
    )?;
    assert_eq!(resized.visible(), 4..12);
    assert_eq!(tiles.hit(3, 2), Some(6)); // Old snapshot remains valid.
    Ok(())
}

#[test]
fn tile_navigation_reveals_ragged_rows_without_wrapping() -> Result<()> {
    let area = Rect::new(0, 0, 9, 4);
    let base = TileOptions::new(3, 2);
    let tiles = Tiles::new(area, 14, base)?;
    assert_eq!(tiles.visible(), 0..6);
    for (i, code, next) in [
        (2, Key::Right, None),
        (3, Key::Left, None),
        (3, Key::Right, Some(4)),
        (1, Key::Left, Some(0)),
        (11, Key::Down, Some(13)),
        (13, Key::Up, Some(10)),
        (8, Key::PageDown, Some(13)),
        (5, Key::PageUp, Some(2)),
        (12, Key::Home, Some(0)),
        (0, Key::End, Some(13)),
        (13, Key::End, None),
        (14, Key::Up, None),
        (2, Key::Enter, None),
        (1, Key::Function(0), None),
    ] {
        assert_eq!(tiles.step(i, code), next, "{i} {code:?}");
    }
    let last = Tiles::new(
        area,
        14,
        TileOptions {
            reveal: Some(99),
            ..base
        },
    )?;
    assert_eq!(last.visible(), 9..14);
    assert_eq!(last.hit(4, 3), Some(13));
    assert_eq!(last.hit(7, 3), None);
    let back = Tiles::new(
        area,
        14,
        TileOptions {
            first: last.first(),
            reveal: Some(7),
            ..base
        },
    )?;
    assert_eq!(back.visible(), 6..12);
    Ok(())
}

#[test]
fn tiles_preserve_capacity_and_support_the_full_index_range() -> Result<()> {
    let area = Rect::new(0, 0, 10, 6);
    let max = u32::MAX as usize;
    let options = TileOptions {
        max_columns: 2,
        max_rows: 2,
        first: max,
        ..Default::default()
    };
    let last = Tiles::new(area, max, options)?;
    assert_eq!(last.visible(), max - 3..max);
    assert_eq!(last.hit(0, 3), Some(max - 1));
    assert_eq!(last.step(max - 2, Key::Down), Some(max - 1));
    assert_eq!(last.rect(usize::MAX), None);
    assert_eq!(last.step(usize::MAX, Key::Home), None);
    for count in [0, 1] {
        let small = Tiles::new(area, count, options)?;
        assert_eq!((small.columns(), small.rows()), (2, 2));
        assert_eq!(small.visible(), 0..count);
        assert_eq!(small.hit(5, 0), None);
    }
    for empty in [Rect::new(0, 0, 10, 0), Rect::new(0, 0, 0, 6)] {
        let hidden = Tiles::new(empty, max, options)?;
        assert_eq!((hidden.columns(), hidden.rows()), (0, 0));
        assert_eq!(hidden.visible(), 0..0);
        assert_eq!(hidden.step(0, Key::End), None);
    }
    let tiny = Rect::new(8191, 8191, 1, 1);
    assert_eq!(
        Tiles::new(tiny, 1, TileOptions::new(8192, 8192))?.rect(0),
        Some(tiny)
    );
    Ok(())
}

#[test]
fn invalid_tile_sizes_and_reserved_reveal_cannot_alias_valid_inputs() {
    let area = Rect::new(0, 0, 10, 6);
    let base = TileOptions::default();
    for bad in [
        TileOptions::new(0, 1),
        TileOptions::new(8193, 1),
        TileOptions {
            gap_y: 8193,
            ..base
        },
        TileOptions {
            max_columns: 8193,
            ..base
        },
        TileOptions {
            reveal: Some(u32::MAX as usize),
            ..base
        },
    ] {
        assert_eq!(Tiles::new(area, 10, bad), Err(Error::InvalidTiles));
    }
    assert_eq!(
        Tiles::new(Rect::new(8192, 0, 1, 1), 10, base),
        Err(Error::InvalidTiles)
    );
    if let Some(large) = (u32::MAX as usize).checked_add(1) {
        assert_eq!(Tiles::new(area, large, base), Err(Error::InvalidTiles));
        assert_eq!(
            Tiles::new(
                area,
                10,
                TileOptions {
                    first: large,
                    ..base
                }
            ),
            Err(Error::InvalidTiles)
        );
    }
}

#[test]
fn resized_or_dropped_surface_retires_rows_until_redrawn() -> Result<()> {
    let mut list = VirtualList::new(5);
    let area = Rect::new(0, 0, 10, 2);
    let mut ui = Tidal::new(10, 2)?;
    list.draw(&mut ui, area, blank)?;
    ui.resize(10, 2)?;
    assert_eq!(ui.resize(0, 1), Err(Error::InvalidSize));
    assert_eq!(list.activation_index(), Some(0));
    let saved = list.clone();
    ui.resize(5, 1)?;
    ui.resize(10, 2)?;
    assert_eq!(list.activation_index(), None);
    assert!(!list.handle(press(Button::Left, 1, 1)));
    assert!(!list.handle(press(Button::WheelDown, 1, 1)));
    list.set_len(5);
    assert!(list.handle(key(Key::Down)));
    assert_eq!(list.selected(), Some(1));
    assert_eq!(list.activation_index(), None);
    list.draw(&mut ui, area, blank)?;
    assert_eq!(list.activation_index(), Some(1));
    assert_eq!(saved.activation_index(), None);
    list.set_len(5);
    assert_eq!(list.activation_index(), Some(1));
    drop(ui);
    assert_eq!(list.activation_index(), None);
    Ok(())
}

#[test]
fn row_callback_must_keep_the_same_surface() -> Result<()> {
    let mut list = VirtualList::new(5);
    let area = Rect::new(0, 0, 10, 2);
    let mut ui = Tidal::new(10, 2)?;
    for replace in [false, true] {
        list.draw(&mut ui, area, blank)?;
        let mut calls = 0;
        let result = list.draw(&mut ui, area, |ui, _, _, _| {
            calls += 1;
            if replace {
                *ui = Tidal::new(10, 2)?;
            } else {
                ui.resize(5, 1)?;
                ui.resize(10, 2)?;
            }
            Ok(())
        });
        assert_eq!(result, Err(Error::InvalidDraw));
        assert_eq!(calls, 1);
        assert_eq!(list.activation_index(), None);
        assert!(!list.handle(press(Button::Left, 1, 1)));
    }
    Ok(())
}
