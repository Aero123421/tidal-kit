use tidal_kit::{
    Button, Error, Event, FocusRegion, FocusRouter, Key, Modifiers, MouseKind, Rect, Result, Tidal,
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
    assert!(focus.route(click).is_none());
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
        assert_eq!(focus.current(), None);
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
    assert_eq!(focus.current(), Some(a.id));
    assert!(!focus.set(b.id));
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
    assert_eq!(focus.route(press).unwrap().target, None);
    focus.sync(&ui, &[a, b.capture()], false)?;
    let hit = focus.route(press).unwrap();
    assert!(hit.activates(2) && hit.inside);
    assert_eq!(
        (hit.focused, hit.captured, hit.x, hit.y),
        (Some(2), Some(2), 1, 1)
    );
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
    let enter = focus.route(key(Key::Enter)).unwrap();
    assert!(enter.consumed && enter.target.is_none());
    focus.sync(&ui, &[FocusRegion::new(3, ui.area()).modal()], true)?;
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
