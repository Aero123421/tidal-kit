use tidal_kit::{
    place_popup, Button, Error, Event, FocusRegion, FocusRouter, Key, Modifiers, MouseKind, Popup,
    PopupAlign, PopupOptions, PopupPolicy, PopupSide, Rect, Result, Tidal,
};

fn key(key: Key) -> Event {
    Event::Key {
        key,
        mods: Default::default(),
    }
}

fn mouse(kind: MouseKind, x: u32, y: u32) -> Event {
    Event::Mouse {
        button: Button::Left,
        kind,
        x,
        y,
        mods: Default::default(),
    }
}

#[test]
fn invalid_frames_clear_stale_targets() -> Result<()> {
    for n in [0, 1025, usize::MAX] {
        assert!(matches!(FocusRouter::new(n), Err(Error::InvalidFocus)));
    }
    let ui = Tidal::new(8, 4)?;
    let mut focus = FocusRouter::new(2)?;
    let a = FocusRegion::new(1, ui.area());
    let b = FocusRegion::new(2, ui.area());
    let click = mouse(MouseKind::Press, 1, 1);
    focus.invalidate();
    assert!(focus.route(click).is_none());
    assert_eq!(focus.hit(1, 1), None);
    let bad: &[&[_]] = &[
        &[FocusRegion::new(0, ui.area())],
        &[a, a],
        &[a.modal()],
        &[a, b, FocusRegion::new(3, ui.area())],
    ];
    for regions in bad {
        focus.sync(&ui, &[a], false)?;
        assert_eq!(focus.route(click).unwrap().target, Some(1));
        assert!(matches!(
            focus.sync(&ui, regions, false),
            Err(Error::InvalidFocus)
        ));
        focus.invalidate();
        assert_eq!(focus.current(), None);
        assert_eq!(focus.hit(1, 1), None);
        assert!(!focus.set(1));
        assert!(focus.route(click).is_none());
    }
    Ok(())
}

#[test]
fn traversal_survives_reordering_and_clips_to_grid() -> Result<()> {
    let mut ui = Tidal::new(8, 4)?;
    let mut focus = FocusRouter::new(3)?;
    let a = FocusRegion::new(1, ui.area());
    let b = FocusRegion::new(u32::MAX, Rect::new(6, 3, 10, 10));
    let c = FocusRegion::new(3, ui.area()).disabled();
    focus.sync(&ui, &[a, c, b], false)?;
    assert_eq!(focus.bounds(b.id), Some(Rect::new(6, 3, 2, 1)));
    assert_eq!(focus.bounds(c.id), None);
    let tab = focus.route(key(Key::Tab)).unwrap();
    assert!(tab.consumed && tab.target.is_none());
    assert_eq!(tab.focused, Some(b.id));
    focus.sync(&ui, &[c, a, b], false)?;
    assert!(focus.route(Event::Unknown([0; 6])).is_none());
    assert!(focus.route(key(Key::Function(0))).is_none());
    assert_eq!(focus.current(), Some(b.id));
    let modified = |key, shift, ctrl| Event::Key {
        key,
        mods: Modifiers {
            shift,
            ctrl,
            alt: false,
        },
    };
    assert_eq!(
        focus.route(modified(Key::Tab, false, true)).unwrap().target,
        Some(b.id)
    );
    assert!(!focus
        .route(modified(Key::Enter, false, true))
        .unwrap()
        .activates(b.id));
    assert_eq!(focus.confirmed(), None);
    assert!(focus
        .route(key(Key::Character(' ')))
        .unwrap()
        .activates(b.id));
    assert_eq!(
        focus
            .route(modified(Key::Tab, true, false))
            .unwrap()
            .focused,
        Some(a.id)
    );
    assert!(focus.set(b.id));
    ui.resize(5, 3)?;
    focus.sync(&ui, &[a, b], false)?;
    assert_eq!(focus.current(), None);
    assert_eq!(focus.neighbor(Key::Left), None);
    assert!(!focus.move_focus(Key::Left));
    let space = focus.route(key(Key::Character(' '))).unwrap();
    assert!(space.consumed && space.target.is_none() && focus.confirmed().is_none());
    assert!(!focus.set(b.id));
    ui.resize(8, 4)?;
    focus.sync(&ui, &[a, b], false)?;
    assert_eq!(focus.current(), Some(b.id));
    Ok(())
}

#[test]
fn arrows_reach_the_field_until_the_host_explicitly_moves_focus() -> Result<()> {
    let ui = Tidal::new(18, 5)?;
    let mut focus = FocusRouter::new(5)?;
    let mut field = tidal_kit::Field::new("abc", 16)?;
    let regions = [
        FocusRegion::new(1, Rect::new(6, 2, 6, 1)),
        FocusRegion::new(2, Rect::new(0, 2, 5, 1)),
        FocusRegion::new(3, Rect::new(13, 2, 5, 1)),
        FocusRegion::new(4, Rect::new(6, 0, 6, 1)),
        FocusRegion::new(5, Rect::new(6, 4, 6, 1)),
    ];
    assert_eq!(focus.neighbor(Key::Left), None);
    focus.sync(&ui, &regions, false)?;
    let routed = focus.route(key(Key::Left)).unwrap();
    assert_eq!(routed.target, Some(1));
    field.handle(routed.event)?;
    assert_eq!(field.state()?.cursor, 2);
    assert_eq!(focus.current(), Some(1));
    for (direction, back, id) in [
        (Key::Left, Key::Right, 2),
        (Key::Right, Key::Left, 3),
        (Key::Up, Key::Down, 4),
        (Key::Down, Key::Up, 5),
    ] {
        assert_eq!(focus.neighbor(direction), Some(id));
        assert_eq!(focus.current(), Some(1));
        assert!(focus.move_focus(direction));
        assert!(!focus.move_focus(direction)); // No wraparound.
        assert_eq!(focus.current(), Some(id));
        assert!(focus.move_focus(back));
    }
    focus.route(key(Key::Enter)).unwrap();
    for code in [Key::Tab, Key::Home, Key::Character('→'), Key::Function(0)] {
        assert_eq!(focus.neighbor(code), None);
        assert!(!focus.move_focus(code));
    }
    assert_eq!(focus.neighbor(Key::Right), Some(3));
    assert_eq!(focus.confirmed(), Some(1)); // Preview is read-only.
    assert!(focus.move_focus(Key::Right));
    assert_eq!(focus.confirmed(), None);
    Ok(())
}

#[test]
fn directional_ranking_uses_overlap_then_gap_then_offset_then_order() -> Result<()> {
    let ui = Tidal::new(16, 8)?;
    let mut focus = FocusRouter::new(6)?;
    let start = FocusRegion::new(1, Rect::new(1, 2, 3, 4));
    let diagonal = FocusRegion::new(2, Rect::new(4, 1, 1, 1)); // Corners touch.
    let centered = FocusRegion::new(3, Rect::new(8, 3, 1, 2));
    let edge = FocusRegion::new(4, Rect::new(6, 5, 1, 1));
    let above = FocusRegion::new(5, Rect::new(6, 3, 1, 1));
    let below = FocusRegion::new(6, Rect::new(6, 4, 1, 1));
    focus.sync(&ui, &[start, diagonal, centered, edge], false)?;
    assert_eq!(focus.neighbor(Key::Right), Some(edge.id));
    for (first, second) in [(above, below), (below, above)] {
        focus.sync(
            &ui,
            &[start, diagonal, centered, edge, first, second],
            false,
        )?;
        assert_eq!(focus.neighbor(Key::Right), Some(first.id));
    }
    focus.sync(&ui, &[start, diagonal], false)?;
    assert_eq!(focus.neighbor(Key::Right), Some(diagonal.id));
    Ok(())
}

#[test]
fn arrows_use_current_clipped_bounds_and_eligible_controls_in_scope() -> Result<()> {
    let mut ui = Tidal::new(16, 10)?;
    let mut focus = FocusRouter::new(7)?;
    let start = FocusRegion::new(1, Rect::new(0, 4, 3, 6));
    let upper = FocusRegion::new(2, Rect::new(9, 5, 3, 1));
    let lower = FocusRegion::new(3, Rect::new(9, 6, 3, 1));
    let regions = [
        start,
        upper,
        lower,
        FocusRegion::new(4, Rect::new(3, 4, 2, 3)).pointer_only(),
        FocusRegion::new(5, Rect::new(5, 4, 2, 3)),
        FocusRegion::new(6, Rect::new(5, 4, 2, 3)).disabled(),
    ];
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.neighbor(Key::Right), Some(lower.id));
    ui.resize(16, 7)?;
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.neighbor(Key::Right), Some(upper.id));
    let dialog = FocusRegion::new(7, Rect::new(12, 5, 4, 1)).modal();
    focus.sync(&ui, &[start.modal(), upper, dialog], true)?;
    assert_eq!(focus.neighbor(Key::Right), Some(dialog.id));
    focus.sync(&ui, &[upper], true)?;
    assert_eq!(focus.current(), None);
    assert!(!focus.move_focus(Key::Left));
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.neighbor(Key::Right), Some(upper.id));
    focus.invalidate();
    assert_eq!(focus.neighbor(Key::Right), None);
    assert!(!focus.move_focus(Key::Right));
    Ok(())
}

#[test]
fn topmost_hit_can_capture_and_clamp_outside_motion() -> Result<()> {
    let ui = Tidal::new(12, 6)?;
    let mut focus = FocusRouter::new(2)?;
    let a = FocusRegion::new(1, ui.area());
    let b = FocusRegion::new(2, Rect::new(3, 2, 5, 3));
    let press = mouse(MouseKind::Press, 4, 3);
    focus.sync(&ui, &[a, b.disabled()], false)?;
    assert_eq!(focus.hit(4, 3), None);
    assert_eq!(focus.hit(3, 1), Some(1));
    assert_eq!(focus.hit(u32::MAX, u32::MAX), None);
    assert_eq!(focus.route(press).unwrap().target, None);
    focus.sync(&ui, &[a, b.capture()], false)?;
    assert_eq!(focus.hit(4, 3), Some(2));
    assert_eq!(focus.current(), Some(1));
    let hit = focus.route(press).unwrap();
    assert!(hit.activates(2) && hit.inside);
    assert_eq!(
        (hit.focused, hit.captured, hit.x, hit.y),
        (Some(2), Some(2), 1, 1)
    );
    assert_eq!(focus.hit(10, 0), Some(1));
    assert_eq!(focus.current(), Some(2));
    let event = mouse(MouseKind::Move, 10, 0);
    let drag = focus.route(event).unwrap();
    assert_eq!(drag.event, event);
    assert_eq!(
        (drag.target, drag.inside, drag.x, drag.y),
        (Some(2), false, 4, 0)
    );
    let end = focus.route(mouse(MouseKind::Release, 10, 0)).unwrap();
    assert_eq!((end.target, end.captured), (Some(2), None));
    focus.route(press);
    assert_eq!(focus.route(Event::Focus(false)).unwrap().captured, None);
    focus.route(press);
    focus.sync(&ui, &[a, b], false)?;
    assert_eq!(focus.route(event).unwrap().captured, None);
    Ok(())
}

#[test]
fn clicking_a_hint_across_redraws_keeps_typing_in_the_field() -> Result<()> {
    use tidal_kit::{ButtonState, Field};

    let ui = Tidal::new(16, 3)?;
    let mut focus = FocusRouter::new(3)?;
    let mut field = Field::new("", 64)?;
    let hint = FocusRegion::new(2, Rect::new(0, 2, 7, 1))
        .pointer_only()
        .capture();
    let regions = [
        hint,
        FocusRegion::new(1, Rect::new(0, 0, 16, 1)),
        FocusRegion::new(3, Rect::new(0, 1, 16, 1)),
    ];
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.current(), Some(1));
    assert!(!focus.set(2));
    assert_eq!(focus.bounds(2), Some(hint.area));
    assert_eq!(focus.hit(1, 2), Some(2));
    let first = focus.route(key(Key::Character('a'))).unwrap();
    assert_eq!(first.target, Some(1));
    field.handle(first.event)?;

    let press = focus.route(mouse(MouseKind::Press, 1, 2)).unwrap();
    assert_eq!(
        (press.target, press.captured, press.focused),
        (Some(2), Some(2), Some(1))
    );
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.button_state(2), ButtonState::Pressed);
    focus.route(mouse(MouseKind::Release, 2, 2)).unwrap();
    assert_eq!(focus.confirmed(), Some(2));
    assert_eq!(focus.button_state(2), ButtonState::Normal);
    let second = focus.route(key(Key::Character('b'))).unwrap();
    assert_eq!(second.target, Some(1));
    field.handle(second.event)?;
    assert_eq!(field.text()?, "ab");
    assert_eq!(focus.route(key(Key::Tab)).unwrap().focused, Some(3));
    assert_eq!(focus.route(key(Key::Tab)).unwrap().focused, Some(1));
    Ok(())
}

#[test]
fn pointer_only_scope_has_no_keyboard_target_and_capture_is_opt_in() -> Result<()> {
    let ui = Tidal::new(8, 1)?;
    let mut focus = FocusRouter::new(1)?;
    let hint = FocusRegion::new(1, ui.area()).pointer_only();
    focus.sync(&ui, &[hint], false)?;
    assert!(!focus.set(1));
    for k in [Key::Tab, Key::Enter, Key::Character(' ')] {
        let routed = focus.route(key(k)).unwrap();
        assert_eq!(
            (routed.focused, routed.target, focus.confirmed()),
            (None, None, None)
        );
    }
    let press = mouse(MouseKind::Press, 0, 0);
    let release = mouse(MouseKind::Release, 0, 0);
    assert!(focus.route(press).unwrap().activates(1));
    assert_eq!(focus.pressed(), None);
    focus.route(release).unwrap();
    assert_eq!(focus.confirmed(), None);
    focus.sync(&ui, &[hint.capture()], false)?;
    focus.route(press).unwrap();
    assert_eq!((focus.current(), focus.pressed()), (None, Some(1)));
    focus.route(release).unwrap();
    assert_eq!((focus.current(), focus.confirmed()), (None, Some(1)));
    Ok(())
}

#[test]
fn pointer_only_capture_cancels_on_owner_change_modal_switch_or_lost_drag() -> Result<()> {
    let ui = Tidal::new(8, 3)?;
    let mut focus = FocusRouter::new(3)?;
    let a = FocusRegion::new(1, Rect::new(0, 0, 8, 1));
    let b = FocusRegion::new(2, Rect::new(0, 1, 8, 1));
    let hint = FocusRegion::new(3, Rect::new(0, 2, 8, 1))
        .capture()
        .pointer_only();
    let press = mouse(MouseKind::Press, 0, 2);
    let late_release = |focus: &mut FocusRouter, cause: &str| {
        assert_eq!(focus.pressed(), None);
        let end = focus.route(mouse(MouseKind::Release, 0, 2)).unwrap();
        assert!(end.consumed && end.target.is_none(), "{cause}: {end:?}");
        assert_eq!(focus.confirmed(), None);
    };
    focus.sync(&ui, &[a, b, hint], false)?;
    focus.route(press).unwrap();
    let hover = focus
        .route(Event::Mouse {
            kind: MouseKind::Move,
            button: Button::None,
            x: 1,
            y: 1,
            mods: Default::default(),
        })
        .unwrap();
    assert_eq!(
        (hover.target, hover.focused, hover.captured),
        (Some(2), Some(1), None)
    );
    late_release(&mut focus, "buttonless move");

    focus.route(press).unwrap();
    focus.sync(&ui, &[a.modal(), hint.modal()], true)?;
    late_release(&mut focus, "new modal");

    focus.sync(&ui, &[a, b, hint], false)?;
    focus.route(press).unwrap();
    assert!(focus.set(2));
    late_release(&mut focus, "explicit focus change");

    focus.route(press).unwrap();
    focus.sync(&ui, &[a, hint], false)?;
    assert_eq!(focus.current(), Some(1));
    late_release(&mut focus, "previous owner removed");
    Ok(())
}

#[test]
fn capture_confirms_a_release_only_over_the_original_exposed_button() -> Result<()> {
    let ui = Tidal::new(10, 2)?;
    let mut focus = FocusRouter::new(2)?;
    let button = FocusRegion::new(1, ui.area()).capture();
    let cover = FocusRegion::new(2, Rect::new(5, 0, 5, 2)).disabled();
    let press = mouse(MouseKind::Press, 1, 0);
    let release = mouse(MouseKind::Release, 2, 0);
    focus.sync(&ui, &[button, cover], false)?;
    assert!(focus.route(press).unwrap().activates(1)); // Immediate activation remains available.
    assert_eq!((focus.pressed(), focus.confirmed()), (Some(1), None));
    focus.sync(&ui, &[button, cover], false)?;
    assert_eq!(focus.pressed(), Some(1));
    assert!(focus.route(mouse(MouseKind::Move, 6, 0)).unwrap().inside);
    assert_eq!(focus.pressed(), None); // Inside the rectangle, but covered.
    focus.route(mouse(MouseKind::Move, 2, 0)).unwrap();
    assert_eq!(focus.pressed(), Some(1));
    assert!(!focus.route(release).unwrap().activates(1));
    assert_eq!((focus.pressed(), focus.confirmed()), (None, Some(1)));
    focus.route(release).unwrap();
    assert_eq!(focus.confirmed(), None);

    focus.route(press).unwrap();
    focus.route(mouse(MouseKind::Release, 6, 0)).unwrap();
    assert_eq!(focus.confirmed(), None);
    focus.route(press).unwrap();
    let overlay = FocusRegion::new(2, Rect::new(1, 0, 1, 1));
    focus.sync(&ui, &[button, overlay], false)?; // Covers the initial press.
    assert_eq!(focus.pressed(), None);
    focus.route(release).unwrap();
    assert_eq!(focus.confirmed(), None);
    Ok(())
}

#[test]
fn interrupted_holds_and_uncaptured_releases_cannot_confirm() -> Result<()> {
    let ui = Tidal::new(8, 2)?;
    let mut focus = FocusRouter::new(1)?;
    let button = FocusRegion::new(1, ui.area());
    let press = mouse(MouseKind::Press, 1, 0);
    let release = mouse(MouseKind::Release, 1, 0);
    focus.sync(&ui, &[button.capture()], false)?;
    for event in [Event::Focus(false), key(Key::Left), Event::PasteBegin] {
        focus.route(press).unwrap();
        assert_eq!(focus.pressed(), Some(1));
        focus.route(event).unwrap();
        assert_eq!(focus.pressed(), None);
        focus.route(release).unwrap();
        assert_eq!(focus.confirmed(), None);
    }
    focus.route(Event::PasteEnd).unwrap();
    focus.sync(&ui, &[button], false)?;
    assert!(focus.route(press).unwrap().activates(1));
    assert_eq!(focus.pressed(), None);
    focus.route(release).unwrap();
    assert_eq!(focus.confirmed(), None);

    focus.route(key(Key::Enter)).unwrap();
    assert_eq!(focus.confirmed(), Some(1));
    focus.sync(&ui, &[button], false)?;
    assert_eq!(focus.confirmed(), None);
    focus.route(key(Key::Character(' '))).unwrap();
    assert_eq!(focus.confirmed(), Some(1));
    assert!(focus.set(1));
    assert_eq!(focus.confirmed(), None);
    Ok(())
}

#[test]
fn modal_restores_focus_without_leaking_paste() -> Result<()> {
    let ui = Tidal::new(12, 6)?;
    let mut focus = FocusRouter::new(3)?;
    let root = [
        FocusRegion::new(1, ui.area()),
        FocusRegion::new(2, ui.area()),
    ];
    focus.sync(&ui, &root, false)?;
    assert!(focus.set(2));
    assert_eq!(focus.route(Event::PasteBegin).unwrap().target, Some(2));
    focus.sync(&ui, &root, true)?;
    assert!(!focus.set(1));
    assert_eq!(focus.bounds(2), None);
    assert_eq!(focus.hit(0, 0), None);
    let enter = focus.route(key(Key::Enter)).unwrap();
    assert!(enter.consumed && enter.target.is_none());
    let anchor = Rect::new(1, 1, 4, 1);
    let menu = place_popup(ui.area(), anchor, PopupOptions::new(6, 2))?.unwrap();
    focus.sync(
        &ui,
        &[root[0], root[1], FocusRegion::new(3, menu.area).modal()],
        true,
    )?;
    assert_eq!(focus.hit(anchor.x, anchor.y), None);
    assert_eq!(focus.hit(menu.area.x, menu.area.y), Some(3));
    let enter = focus.route(key(Key::Enter)).unwrap();
    assert!(enter.consumed && enter.activates(3));
    focus.sync(&ui, &root, false)?;
    assert_eq!(focus.current(), Some(2));
    for event in [Event::PasteByte(b'x'), Event::PasteEnd] {
        let route = focus.route(event).unwrap();
        assert!(route.consumed && route.target.is_none());
    }
    Ok(())
}

#[test]
fn popup_flips_shifts_and_tries_adjacent_edges_only_when_requested() -> Result<()> {
    let bounds = Rect::new(2, 3, 22, 10);
    let anchor = Rect::new(20, 11, 3, 1);
    let mut options = PopupOptions::new(9, 4);
    assert_eq!(
        place_popup(bounds, anchor, options)?,
        Some(Popup {
            area: Rect::new(15, 7, 9, 4),
            side: PopupSide::Above
        })
    );
    options.policy = PopupPolicy::FixedSide;
    options.gap = 1;
    assert_eq!(place_popup(bounds, anchor, options)?, None);
    options.height = 5;
    options.align = PopupAlign::Center;
    options.policy = PopupPolicy::Around;
    assert_eq!(
        place_popup(bounds, Rect::new(3, 6, 3, 3), options)?,
        Some(Popup {
            area: Rect::new(7, 5, 9, 5),
            side: PopupSide::RightOf
        })
    );
    let options = PopupOptions {
        side: PopupSide::RightOf,
        gap: 1,
        align: PopupAlign::End,
        ..PopupOptions::new(5, 3)
    };
    assert_eq!(
        place_popup(bounds, Rect::new(20, 5, 2, 4), options)?,
        Some(Popup {
            area: Rect::new(14, 6, 5, 3),
            side: PopupSide::LeftOf
        })
    );
    Ok(())
}

#[test]
fn popup_uses_the_visible_anchor_and_prefers_the_requested_side_on_ties() -> Result<()> {
    let bounds = Rect::new(5, 4, 9, 5);
    let anchor = Rect::new(2, 5, 6, 2);
    let mut options = PopupOptions::new(7, 3);
    assert_eq!(
        place_popup(bounds, anchor, options)?.unwrap().area,
        Rect::new(5, 7, 7, 2)
    );
    let middle = Rect::new(7, 6, 1, 1);
    assert_eq!(
        place_popup(bounds, middle, options)?.unwrap().side,
        PopupSide::Below
    );
    options.side = PopupSide::Above;
    assert_eq!(
        place_popup(bounds, middle, options)?.unwrap().side,
        PopupSide::Above
    );
    for hidden in [Rect::default(), Rect::new(2, 4, 3, 1), bounds] {
        assert_eq!(place_popup(bounds, hidden, options)?, None);
    }
    for opts in [
        PopupOptions::new(0, 1),
        PopupOptions::new(1, 0),
        PopupOptions {
            gap: 8192,
            ..options
        },
    ] {
        assert_eq!(place_popup(bounds, middle, opts)?, None);
    }
    Ok(())
}

#[test]
fn popup_geometry_rejects_out_of_range_endpoints_without_wrapping() {
    let bounds = Rect::new(0, 0, 8192, 8192);
    let anchor = Rect::new(8191, 8191, 1, 1);
    let options = PopupOptions::new(8192, 8192);
    for invalid in [
        Rect::new(8192, 0, 1, 1),
        Rect::new(0, 8191, 1, 2),
        Rect::new(u32::MAX, 1, 2, 1),
    ] {
        assert_eq!(
            place_popup(bounds, invalid, options),
            Err(Error::InvalidPopup)
        );
        assert_eq!(
            place_popup(invalid, anchor, options),
            Err(Error::InvalidPopup)
        );
    }
    for invalid in [
        PopupOptions::new(8193, 1),
        PopupOptions::new(1, u32::MAX),
        PopupOptions {
            gap: 8193,
            ..options
        },
    ] {
        assert_eq!(
            place_popup(bounds, anchor, invalid),
            Err(Error::InvalidPopup)
        );
    }
}

#[test]
fn invalidation_consumes_until_sync_and_restores_modal_focus() -> Result<()> {
    let ui = Tidal::new(8, 2)?;
    let mut focus = FocusRouter::new(2)?;
    let root = [
        FocusRegion::new(1, Rect::new(0, 0, 8, 1)),
        FocusRegion::new(2, Rect::new(0, 1, 8, 1)).capture(),
    ];
    focus.sync(&ui, &root, false)?;
    let press = mouse(MouseKind::Press, 3, 1);
    assert_eq!(focus.route(press).unwrap().captured, Some(2));
    assert_eq!(focus.pressed(), Some(2));
    focus.invalidate();
    focus.invalidate();
    assert_eq!(focus.pressed(), None);
    assert_eq!(focus.current(), None);
    assert_eq!(focus.hit(3, 1), None);
    assert_eq!(focus.bounds(2), None);
    assert!(!focus.set(1));
    for event in [
        press,
        mouse(MouseKind::Release, 3, 1),
        key(Key::Enter),
        key(Key::Tab),
        Event::PasteBegin,
    ] {
        let route = focus.route(event).unwrap();
        assert!(route.consumed && !route.inside);
        assert_eq!(
            (route.target, route.focused, route.captured),
            (None, None, None)
        );
        assert_eq!((route.x, route.y), (0, 0));
        assert_eq!(focus.confirmed(), None);
    }
    focus.sync(&ui, &[FocusRegion::new(3, ui.area()).modal()], true)?;
    assert_eq!(focus.current(), Some(3));
    focus.route(key(Key::Enter)).unwrap();
    assert_eq!(focus.confirmed(), Some(3));
    focus.invalidate();
    assert_eq!(focus.confirmed(), None);
    focus.sync(&ui, &root, false)?;
    assert_eq!(focus.current(), Some(2));

    // Reusing the same ID does not grant it ownership of a paste tail.
    assert_eq!(focus.route(Event::PasteBegin).unwrap().target, Some(2));
    focus.invalidate();
    focus.sync(&ui, &root, false)?;
    assert_eq!(focus.current(), Some(2));
    for event in [Event::PasteByte(b'x'), Event::PasteEnd] {
        let route = focus.route(event).unwrap();
        assert!(route.consumed && route.target.is_none());
    }
    assert_eq!(focus.route(key(Key::Enter)).unwrap().target, Some(2));
    Ok(())
}

#[test]
fn captured_button_shows_press_without_changing_the_label() -> Result<()> {
    use tidal_kit::{Attrs, ButtonState::*, Mode, Theme};
    let mut ui = Tidal::new(12, 3)?;
    ui.set_mode(Mode::Mono)?;
    let area = Rect::new(0, 0, 12, 1);
    let mut focus = FocusRouter::new(3)?;
    let regions = [
        FocusRegion::new(1, area).capture(),
        FocusRegion::new(2, Rect::new(0, 1, 12, 1)),
        FocusRegion::new(3, Rect::new(0, 2, 12, 1)).disabled(),
    ];
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.button_state(1), Focused);
    assert_eq!(focus.button_state(2), Normal);
    assert_eq!(focus.button_state(3), Disabled);
    let theme = Theme::default();
    ui.button(area, "保存", true, theme)?;
    let label = ui.snapshot()?;
    ui.render()?;
    ui.button_state(area, "保存", focus.button_state(1), theme)?;
    assert!(ui.render()?.is_empty());
    focus.route(mouse(MouseKind::Press, 4, 0)).unwrap();
    focus.sync(&ui, &regions, false)?;
    assert_eq!(focus.button_state(1), Pressed);
    ui.button_state(area, "保存", focus.button_state(1), theme)?;
    assert_eq!(ui.snapshot()?, label);
    assert!(ui
        .cell_at(4, 0)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::UNDERLINE));
    assert!(!ui.render()?.is_empty());
    focus.route(mouse(MouseKind::Move, 4, 1)).unwrap();
    assert_eq!(focus.button_state(1), Focused);
    focus.route(mouse(MouseKind::Release, 4, 1)).unwrap();
    assert_eq!(focus.confirmed(), None);
    focus.invalidate();
    assert_eq!(focus.button_state(1), Disabled);
    Ok(())
}

#[test]
fn caption_counts_whole_glyphs_through_clipping_and_overlays() -> Result<()> {
    use tidal_kit::Caption::*;
    let ui = Tidal::new(8, 2)?;
    let mut focus = FocusRouter::new(2)?;
    let region = |x, w| FocusRegion::new(1, Rect::new(x, 0, w, 1));
    assert_eq!(focus.button_caption(1, "削除"), Hidden);
    for (x, width, expected) in [
        (4, 4, Full),
        (5, 4, Partial), // the last glyph crosses the edge
        (7, 4, Hidden),  // only half of the first glyph fits
        (0, 2, Partial), // the button itself truncates the label
        (0, 1, Hidden),  // only an ellipsis fits
    ] {
        focus.sync(&ui, &[region(x, width)], false)?;
        assert_eq!(focus.button_caption(1, "削除"), expected);
    }
    let cover = FocusRegion::new(2, Rect::new(0, 0, 1, 1)).disabled();
    focus.sync(&ui, &[region(0, 4), cover], false)?;
    assert_eq!(focus.button_caption(1, "削除"), Partial);
    assert_eq!(focus.button_caption(2, "x"), Hidden);
    focus.sync(&ui, &[region(0, 2), cover], false)?;
    assert_eq!(focus.button_caption(1, "海"), Hidden); // continuation alone
    assert_eq!(focus.button_caption(0, "x"), Hidden);
    assert_eq!(focus.button_caption(1, "  "), Hidden);
    focus.sync(&ui, &[region(0, 8)], false)?;
    assert_eq!(focus.button_caption(1, "👩‍💻"), Full);
    assert_eq!(
        focus.button_caption(1, &"A".repeat(tidal_kit::MAX_TEXT_BYTES + 1)),
        Hidden
    );
    focus.invalidate();
    assert_eq!(focus.button_caption(1, "削除"), Hidden);
    Ok(())
}

#[test]
fn exposed_padding_can_confirm_but_cannot_make_an_action_readable() -> Result<()> {
    use tidal_kit::Caption::*;
    let ui = Tidal::new(10, 1)?;
    let mut focus = FocusRouter::new(2)?;
    let button = FocusRegion::new(1, Rect::new(0, 0, 10, 1)).capture();
    let overlay = FocusRegion::new(2, Rect::new(2, 0, 6, 1)).disabled();
    focus.sync(&ui, &[button, overlay], false)?;
    assert_eq!(focus.hit(0, 0), Some(1));
    focus.route(mouse(MouseKind::Press, 0, 0)).unwrap();
    focus.route(mouse(MouseKind::Release, 0, 0)).unwrap();
    assert_eq!(focus.confirmed(), Some(1));
    assert_eq!(focus.button_caption(1, "Delete"), Hidden);
    focus.sync(&ui, &[overlay, button], false)?;
    focus.route(key(Key::Enter)).unwrap();
    assert_eq!(focus.button_caption(1, "Delete"), Full);
    assert_eq!(focus.confirmed(), Some(1));
    Ok(())
}

#[test]
fn a_press_belongs_to_one_surface_and_one_size_generation() -> Result<()> {
    use tidal_kit::Caption::*;
    let mut a = Tidal::new(8, 2)?;
    let b = Tidal::new(8, 2)?;
    let mut focus = FocusRouter::new(1)?;
    let regions = [FocusRegion::new(1, Rect::new(0, 0, 8, 1)).capture()];
    let press = mouse(MouseKind::Press, 3, 0);
    let release = mouse(MouseKind::Release, 3, 0);
    focus.sync(&a, &regions, false)?;
    focus.route(press).unwrap();
    a.resize(8, 2)?; // same size keeps capture
    assert_eq!(focus.pressed(), Some(1));
    a.resize(8, 3)?;
    a.resize(8, 2)?;
    assert_eq!(focus.pressed(), None);
    assert_eq!(focus.button_caption(1, "Delete"), Hidden);
    focus.sync(&a, &regions, false)?;
    let late = focus.route(release).unwrap();
    assert!(late.consumed && late.target.is_none());
    assert_eq!(focus.confirmed(), None);

    focus.route(press).unwrap();
    assert_eq!(focus.pressed(), Some(1));
    focus.sync(&b, &regions, false)?;
    assert_eq!(focus.button_caption(1, "Delete"), Full);
    assert_eq!(focus.pressed(), None);
    let late = focus.route(release).unwrap();
    assert!(late.consumed && late.target.is_none());
    assert_eq!(focus.confirmed(), None);
    focus.route(press).unwrap();
    focus.route(release).unwrap();
    assert_eq!(focus.confirmed(), Some(1));
    drop(b);
    assert_eq!(focus.confirmed(), None);
    assert_eq!(focus.button_caption(1, "Delete"), Hidden);
    let stale = focus.route(key(Key::Enter)).unwrap();
    assert!(stale.consumed && stale.target.is_none());
    focus.sync(&a, &regions, false)?;
    assert_eq!(focus.button_caption(1, "Delete"), Full);
    Ok(())
}

#[test]
fn nested_dialogs_restore_the_parent_and_root() -> Result<()> {
    let ui = Tidal::new(20, 4)?;
    let mut f = FocusRouter::new(2)?;
    let a = FocusRegion::new(10, Rect::new(0, 0, 6, 1));
    let b = FocusRegion::new(11, Rect::new(0, 1, 6, 1));
    let root = [a, b];
    let review = [a.modal(), b.modal()];
    f.sync_path(&ui, &root, &[])?;
    assert!(f.set(11));
    f.sync(&ui, &review, true)?;
    assert_eq!(f.current(), Some(10));
    assert!(f.set(11));
    f.invalidate();
    let enter = key(Key::Enter);
    assert!(f.route(enter).unwrap().target.is_none());
    f.sync_path(&ui, &[a.modal()], &[1, 7])?;
    assert_eq!(f.current(), Some(10));
    f.sync_path(&ui, &[], &[1, 7])?;
    assert!(f.route(enter).unwrap().consumed);
    assert_eq!(f.confirmed(), None);
    let clipped = FocusRegion::new(11, Rect::default()).modal();
    f.sync_path(&ui, &[a.modal(), clipped], &[1])?;
    assert_eq!(f.current(), None);
    assert!(f.route(enter).unwrap().consumed);
    f.sync(&ui, &review, true)?;
    assert_eq!(f.current(), Some(11));
    f.sync_path(&ui, &[a.modal()], &[1, 7])?;
    f.sync_path(&ui, &[a.modal(), b.modal().disabled()], &[1])?;
    assert_eq!(f.current(), Some(10));
    f.sync(&ui, &root, false)?;
    assert_eq!(f.current(), Some(11));
    Ok(())
}

#[test]
fn replacement_cancels_reused_controls_and_orphaned_paste() -> Result<()> {
    let ui = Tidal::new(20, 4)?;
    let mut f = FocusRouter::new(2)?;
    let controls = [
        FocusRegion::new(10, Rect::new(0, 0, 6, 1)).modal(),
        FocusRegion::new(11, Rect::new(0, 1, 6, 1))
            .modal()
            .capture(),
    ];
    let mut path = [7, 9];
    f.sync_path(&ui, &controls, &path)?;
    f.route(mouse(MouseKind::Press, 1, 1)).unwrap();
    f.sync_path(&ui, &controls, &path)?;
    assert_eq!(f.pressed(), Some(11));
    path[1] = 12;
    f.sync_path(&ui, &controls, &path)?;
    assert_eq!(f.current(), Some(10));
    assert_eq!((f.pressed(), f.captured()), (None, None));
    assert_eq!(
        f.route(mouse(MouseKind::Release, 1, 1)).unwrap().target,
        None
    );
    assert_eq!(f.confirmed(), None);
    assert_eq!(f.route(Event::PasteBegin).unwrap().target, Some(10));
    path[0] = 8;
    f.sync_path(&ui, &controls, &path)?;
    for event in [Event::PasteByte(b'x'), Event::PasteEnd] {
        let route = f.route(event).unwrap();
        assert!(route.consumed && route.target.is_none());
    }
    Ok(())
}

#[test]
fn invalid_paths_clear_all_saved_focus() -> Result<()> {
    let ui = Tidal::new(20, 4)?;
    let mut f = FocusRouter::new(2)?;
    let root = [
        FocusRegion::new(10, Rect::new(0, 0, 6, 1)),
        FocusRegion::new(11, Rect::new(0, 1, 6, 1)),
    ];
    let modal = [root[0].modal()];
    let path: Vec<u32> = (1..=FocusRouter::MAX_DEPTH as u32 + 1).collect();
    for bad in [&[0][..], &[7, 7], &path] {
        f.sync(&ui, &root, false)?;
        assert!(f.set(11));
        f.sync_path(&ui, &modal, &path[..FocusRouter::MAX_DEPTH])?;
        assert_eq!(f.current(), Some(10));
        assert!(matches!(
            f.sync_path(&ui, &modal, bad),
            Err(Error::InvalidFocus)
        ));
        assert!(f.route(key(Key::Enter)).is_none());
        assert_eq!(f.hit(0, 0), None);
        f.sync_path(&ui, &root, &[])?;
        assert_eq!(f.current(), Some(10));
    }
    Ok(())
}
