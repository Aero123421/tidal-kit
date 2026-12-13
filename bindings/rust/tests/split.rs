use tidal_kit::{
    Axis, Button, Error, Event, Key, Modifiers, MouseKind, NarrowPane, Rect, Result, Split,
    SplitOptions,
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
fn drag_cancel_and_narrow_layout_preserve_the_keyboard_choice() -> Result<()> {
    let area = Rect::new(5, 2, 41, 10);
    let options = SplitOptions {
        min_first: 8,
        min_second: 12,
        initial_percent: 40,
        narrow: NarrowPane::Second,
        ..Default::default()
    };
    let mut split = Split::default();
    let panes = split.layout(area, options)?;
    assert_eq!(panes.first, Rect::new(5, 2, 16, 10));
    assert_eq!(panes.divider, Rect::new(21, 2, 1, 10));
    assert_eq!(panes.second, Rect::new(22, 2, 24, 10));
    let shift_right = Event::Key {
        key: Key::Right,
        mods: Modifiers {
            shift: true,
            ..Default::default()
        },
    };
    assert!(!split.handle(shift_right, false));
    assert!(split.handle(shift_right, true));
    assert_eq!(split.position(), 5250);
    let moved = split.layout(area, options)?;
    assert_eq!(moved.first.w, 21);
    assert!(split.handle(mouse(MouseKind::Press, 26, 5), false));
    assert!(split.handle(mouse(MouseKind::Move, 100, 5), false));
    assert_eq!(split.layout(area, options)?.first.w, 28);
    assert!(split.dragging());
    assert_eq!(split.position(), 7000);
    assert!(split.handle(key(Key::Escape), false));
    assert!(!split.dragging());
    assert_eq!(split.position(), 5250);

    let small = Rect { w: 20, ..area };
    let collapsed = split.layout(small, options)?;
    assert_eq!(collapsed.second, small);
    assert_eq!((collapsed.first.w, collapsed.divider.w), (0, 0));
    assert_eq!(split.layout(area, options)?, moved);
    assert!(split.handle(key(Key::Enter), true));
    assert_eq!(split.position(), 0);
    assert_eq!(split.layout(area, options)?, panes);
    Ok(())
}

#[test]
fn rows_have_independent_limits_and_middle_click_reset() -> Result<()> {
    let area = Rect::new(4, 3, 12, 11);
    let options = SplitOptions {
        axis: Axis::Rows,
        min_first: 2,
        min_second: 3,
        ..Default::default()
    };
    let mut split = Split::default();
    let start = split.layout(area, options)?;
    assert_eq!(start.divider, Rect::new(4, 8, 12, 1));
    assert!(!split.handle(key(Key::Right), true));
    for ctrl in [false, true] {
        let mods = Modifiers {
            ctrl,
            alt: !ctrl,
            shift: false,
        };
        assert!(!split.handle(
            Event::Key {
                key: Key::Down,
                mods
            },
            true
        ));
    }
    for (k, height) in [(Key::Down, 6), (Key::Up, 5), (Key::Home, 2), (Key::End, 7)] {
        assert!(split.handle(key(k), true));
        assert_eq!(split.layout(area, options)?.first.h, height);
    }
    assert!(split.handle(mouse(MouseKind::Press, 5, 10), false));
    assert!(split.handle(mouse(MouseKind::Move, 5, 0), false));
    assert!(split.handle(mouse(MouseKind::Release, 5, 0), false));
    assert!(!split.dragging());
    assert_eq!(split.layout(area, options)?.first.h, 2);
    let reset = Event::Mouse {
        button: Button::Middle,
        kind: MouseKind::Press,
        x: 5,
        y: 5,
        mods: Default::default(),
    };
    assert!(split.handle(reset, false));
    assert_eq!(split.layout(area, options)?, start);
    Ok(())
}

#[test]
fn interrupted_drag_reverts_without_swallowing_blur_or_paste() -> Result<()> {
    let area = Rect::new(0, 0, 21, 5);
    let options = SplitOptions::default();
    let mut split = Split::default();
    for interrupt in [Some(Event::Focus(false)), Some(Event::PasteBegin), None] {
        split.layout(area, options)?;
        assert!(split.handle(mouse(MouseKind::Press, 10, 1), false));
        assert!(split.handle(mouse(MouseKind::Move, 14, 1), false));
        assert_eq!(split.position(), 7000);
        if let Some(event) = interrupt {
            assert!(!split.handle(event, false));
        } else {
            split.layout(Rect { h: 4, ..area }, options)?;
        }
        assert!(!split.dragging());
        assert_eq!(split.position(), 0);
    }
    Ok(())
}

#[test]
fn restoring_clears_hits_and_rejected_input_preserves_layout() -> Result<()> {
    let area = Rect::new(0, 0, 41, 8);
    let options = SplitOptions::default();
    let mut split = Split::default();
    assert!(!split.handle(key(Key::Right), true));
    split.layout(area, options)?;
    split.set_position(2500)?;
    assert!(!split.handle(mouse(MouseKind::Press, 20, 1), false));
    assert!(!split.handle(key(Key::Home), true));
    assert_eq!(split.layout(area, options)?.first.w, 10);
    assert_eq!(split.set_position(10_000), Err(Error::InvalidSplit));
    for invalid in [
        SplitOptions {
            min_first: 0,
            ..options
        },
        SplitOptions {
            min_second: 8193,
            ..options
        },
        SplitOptions {
            initial_percent: 0,
            ..options
        },
        SplitOptions {
            initial_percent: 100,
            ..options
        },
    ] {
        assert_eq!(split.layout(area, invalid), Err(Error::InvalidSplit));
    }
    for invalid in [Rect::new(8192, 0, 1, 1), Rect::new(0, u32::MAX, 1, 2)] {
        assert_eq!(split.layout(invalid, options), Err(Error::InvalidSplit));
    }
    assert!(!split.handle(Event::Unknown([0; 6]), true));
    assert_eq!(split.position(), 2500);
    assert!(split.handle(mouse(MouseKind::Press, 10, 1), false));
    split.set_position(0)?;
    assert!(!split.dragging());
    assert_eq!(split.layout(area, options)?.first.w, 20);
    split.layout(Rect::new(8192, 8192, 0, 0), options)?;
    assert!(!split.handle(mouse(MouseKind::Press, 20, 1), false));
    Ok(())
}

#[test]
fn captured_release_uses_absolute_coordinates() -> Result<()> {
    use tidal_kit::{FocusRegion, FocusRouter, Tidal};
    let ui = Tidal::new(40, 10)?;
    let mut router = FocusRouter::new(2)?;
    let mut split = Split::default();
    let area = Rect::new(4, 1, 21, 6);
    let options = SplitOptions::default();
    let panes = split.layout(area, options)?;
    router.sync(
        &ui,
        &[
            FocusRegion::new(1, panes.first),
            FocusRegion::new(2, panes.divider).capture(),
        ],
        false,
    )?;
    for event in [
        mouse(MouseKind::Press, 14, 2),
        mouse(MouseKind::Release, 20, 9),
    ] {
        let routed = router.route(event).unwrap();
        assert_eq!(routed.target, Some(2));
        assert!(split.handle(routed.event, routed.focused == Some(2)));
    }
    assert_eq!(split.layout(area, options)?.first.w, 16);
    assert!(!split.dragging());
    Ok(())
}
