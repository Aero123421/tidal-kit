use std::time::Duration;
use tidal_kit::{
    Action, App, Error, Event, Key, Modifiers, Options, Result, Style, TestScreen, Tidal,
};

#[derive(Default)]
struct Probe {
    ticks: usize,
    draws: usize,
    events: Vec<Event>,
    fail: bool,
    quit_tick: bool,
}

impl App for Probe {
    fn tick(&mut self) -> Action {
        self.ticks += 1;
        if self.quit_tick {
            Action::Quit
        } else {
            Action::Redraw
        }
    }

    fn event(&mut self, event: Event) -> Action {
        self.events.push(event);
        match event {
            Event::PasteByte(b'!') => Action::Quit,
            Event::Focus(_) | Event::PasteEnd => Action::Ignore,
            _ => Action::Redraw,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        self.draws += 1;
        if self.fail {
            return Err(Error::InvalidLayout);
        }
        ui.clear(0);
        ui.text(0, 0, &format!("海{}", self.ticks), Style::default())?;
        Ok(())
    }
}

fn options(tick_interval: Duration) -> Options {
    Options {
        tick_interval,
        ..Options::default()
    }
}

#[test]
fn clock_focus_resize_and_diff() -> Result<()> {
    let mut app = Probe::default();
    let mut s = TestScreen::new(&mut app, 5, 1, options(Duration::from_nanos(1)))?;
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(s.snapshot()?, "海1  ");
    assert_eq!(s.step(Duration::from_nanos(999_999))?, None);
    assert!(s.step(Duration::from_nanos(1))?.unwrap() > 0);
    assert!(s.step(Duration::MAX)?.unwrap() > 0);
    assert_eq!(s.step(Duration::ZERO)?, None);
    assert_eq!(s.app().ticks, 3);
    s.dispatch(Event::Focus(false));
    assert_eq!(s.step(Duration::MAX)?, Some(0));
    assert_eq!(s.step(Duration::MAX)?, None);
    s.dispatch(Event::Focus(true));
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(s.resize(0, 1), Err(Error::InvalidSize));
    s.resize(5, 1)?;
    assert_eq!(s.step(Duration::ZERO)?, None);
    assert_eq!(s.snapshot()?, "海4  ");
    s.resize(3, 2)?;
    assert_eq!(s.snapshot()?, "   \n   ");
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(s.snapshot()?, "海4\n   ");
    Ok(())
}

#[test]
fn parser_paste_and_shortcuts() -> Result<()> {
    let mut app = Probe::default();
    let mut s = TestScreen::new(&mut app, 5, 1, Options::default())?;
    s.step(Duration::ZERO)?;
    s.feed(b"\x1b[");
    assert_eq!(s.step(Duration::MAX)?, None);
    s.feed(b"A\x1b");
    assert_eq!(s.app().events.len(), 1);
    s.timeout();
    let key = |key| Event::Key {
        key,
        mods: Modifiers::default(),
    };
    assert_eq!(s.app().events, [key(Key::Up), key(Key::Escape)]);
    s.paste(b"\x03\xff");
    assert_eq!(
        &s.app().events[2..],
        &[
            Event::PasteBegin,
            Event::PasteByte(3),
            Event::PasteByte(255),
            Event::PasteEnd
        ]
    );
    assert_eq!(s.step(Duration::ZERO)?, Some(0));
    assert_eq!(s.app().draws, 2);
    // Gaining focus invalidates the baseline even if the grid stays identical.
    s.dispatch(Event::Focus(true));
    assert!(s.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(
        s.dispatch(Event::Key {
            key: Key::Character('c'),
            mods: Modifiers {
                ctrl: true,
                alt: true,
                shift: false
            }
        }),
        Action::Redraw
    );
    s.feed(b"\x03q");
    assert!(s.finished());
    assert_eq!(s.dispatch(key(Key::Enter)), Action::Quit);
    assert_eq!(s.step(Duration::MAX)?, None);
    assert_eq!(s.app().events.len(), 8);
    Ok(())
}

#[test]
fn stops_mid_paste_on_tick_and_on_draw_error() -> Result<()> {
    let mut app = Probe::default();
    assert!(matches!(
        TestScreen::new(&mut app, 0, 1, Options::default()),
        Err(Error::InvalidSize)
    ));
    assert!(matches!(
        TestScreen::new(&mut app, 1, 1, options(Duration::MAX)),
        Err(Error::InvalidInterval)
    ));
    {
        let mut s = TestScreen::new(&mut app, 3, 1, Options::default())?;
        s.paste(b"!more");
        assert!(s.finished());
        assert_eq!(s.app().events, [Event::PasteBegin, Event::PasteByte(b'!')]);
    }
    app.quit_tick = true;
    {
        let mut s = TestScreen::new(&mut app, 3, 1, options(Duration::from_secs(1)))?;
        assert_eq!(s.step(Duration::ZERO)?, None);
        assert!(s.finished());
        assert_eq!(s.app().draws, 0);
    }
    app.fail = true;
    let mut s = TestScreen::new(&mut app, 3, 1, Options::default())?;
    assert_eq!(s.step(Duration::ZERO), Err(Error::InvalidLayout));
    assert!(s.finished());
    assert_eq!(s.step(Duration::ZERO)?, None);
    Ok(())
}

#[test]
fn ordinary_mouse_events_keep_integer_cells_and_forward_once() -> Result<()> {
    use tidal_kit::{Button, MouseKind, MousePixels};
    let mut app = Probe::default();
    let mut screen = TestScreen::new(
        &mut app,
        8,
        4,
        Options {
            mouse: true,
            ..Default::default()
        },
    )?;
    screen.feed(b"\x1b[<35;3;2M");
    let event = Event::Mouse {
        button: Button::None,
        kind: MouseKind::Move,
        x: 2,
        y: 1,
        mods: Modifiers::default(),
    };
    assert_eq!(screen.app().events, [event]);
    assert_eq!(event.mouse_position(None), Some((2.5, 1.5)));
    let p = MousePixels {
        x: 17,
        y: 31,
        cell_width: 8,
        cell_height: 16,
    };
    assert_eq!(event.mouse_position(Some(p)), Some((17.5 / 8., 31.5 / 16.)));
    assert_eq!(
        event.mouse_position(Some(MousePixels {
            cell_height: 0,
            ..p
        })),
        Some((2.5, 1.5))
    );
    assert_eq!(Event::PasteEnd.mouse_position(Some(p)), None);
    Ok(())
}
