use std::time::Duration;
use tidal_kit::{
    Action, Align, App, Error, Event, Options, Result, TerminalOptions, TestScreen, Theme, Tidal,
    VirtualList,
};

fn inline(rows: u16) -> Options {
    Options {
        terminal: TerminalOptions {
            controlling_tty: true,
            inline_rows: rows,
        },
        ..Options::default()
    }
}

#[derive(Default)]
struct Prompt {
    list: VirtualList,
    draws: usize,
}

impl App for Prompt {
    fn event(&mut self, event: Event) -> Action {
        if self.list.handle(event) {
            Action::Redraw
        } else {
            Action::Ignore
        }
    }
    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        self.draws += 1;
        let area = ui.area();
        ui.clear(0);
        self.list.draw(ui, area, |ui, row, index, _| {
            ui.label(row, &format!("海{index}"), Align::Left, Theme::default())
        })
    }
}

#[test]
fn inline_list_tracks_physical_height_and_keeps_selection_visible() -> Result<()> {
    let mut app = Prompt {
        list: VirtualList::new(10),
        ..Prompt::default()
    };
    let mut screen = TestScreen::new(&mut app, 4, 30, inline(2))?;
    let first = screen.step(Duration::ZERO)?.unwrap();
    assert!(first > 0);
    assert_eq!(screen.snapshot()?, "海0 \n海1 ");
    screen.resize(4, 12)?;
    assert_eq!(screen.snapshot()?, "海0 \n海1 ");
    assert_eq!(screen.step(Duration::ZERO)?, Some(first));
    screen.resize(4, 12)?;
    assert_eq!(screen.step(Duration::ZERO)?, None);
    screen.feed(b"\x1b[6~");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.app().list.selected(), Some(2));
    screen.resize(4, 1)?;
    assert_eq!(screen.snapshot()?, "    ");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "海2 ");
    screen.resize(3, 24)?;
    assert_eq!(screen.snapshot()?, "   \n   ");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "海2\n海3");
    assert_eq!(screen.app().draws, 5);
    Ok(())
}

#[test]
fn invalid_options_and_failed_resizes_do_not_change_the_baseline() -> Result<()> {
    let mut app = Prompt::default();
    for options in [
        inline(8193),
        Options {
            mouse: true,
            ..inline(1)
        },
    ] {
        assert!(matches!(
            TestScreen::new(&mut app, 4, 4, options),
            Err(Error::InvalidTerminalOptions)
        ));
    }
    for (w, h) in [(1, 0), (0, 1), (1, 8193), (8193, 1), (8192, 129)] {
        assert!(matches!(
            TestScreen::new(&mut app, w, h, inline(8192)),
            Err(Error::InvalidSize)
        ));
    }
    let mut screen = TestScreen::new(&mut app, 8192, 8192, inline(1))?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?.len(), 8192);
    for (w, h) in [(1, 0), (0, 1), (1, 8193), (8193, 1)] {
        assert_eq!(screen.resize(w, h), Err(Error::InvalidSize));
    }
    screen.resize(8192, 8192)?;
    assert_eq!(screen.step(Duration::ZERO)?, None);
    assert_eq!(screen.app().draws, 1);
    Ok(())
}

#[test]
fn inline_ignores_window_mouse_reports() -> Result<()> {
    use tidal_kit::{Button, MouseKind};

    #[derive(Default)]
    struct Events(Vec<Event>);
    impl App for Events {
        fn event(&mut self, event: Event) -> Action {
            self.0.push(event);
            Action::Redraw
        }
        fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
            ui.clear(0);
            Ok(())
        }
    }

    let mut app = Events::default();
    let mut screen = TestScreen::new(&mut app, 10, 8, inline(2))?;
    let click = Event::Mouse {
        button: Button::Left,
        kind: MouseKind::Press,
        x: 1,
        y: 0,
        mods: Default::default(),
    };
    for (index, height) in [8, 6, 1, 2].into_iter().enumerate() {
        screen.resize(10, height)?;
        assert!(screen.step(Duration::ZERO)?.is_some());
        assert_eq!(screen.dispatch(click), Action::Ignore);
        assert_eq!(screen.dispatch_mouse(click, None)?, Action::Ignore);
        screen.feed(b"\x1b[<0;2;1M\x1b[<0;2;1m");
        assert_eq!(screen.step(Duration::ZERO)?, None);
        screen.feed(b"\r");
        assert_eq!(screen.app().0.len(), index + 1);
        assert!(matches!(screen.app().0[index], Event::Key { .. }));
    }
    Ok(())
}
