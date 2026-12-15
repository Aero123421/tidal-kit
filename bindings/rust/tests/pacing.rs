use std::{cell::Cell, time::Duration};
use tidal_kit::{
    Action, App, Error, Event, Key, Options, Result, SessionOptions, Style, TestScreen, Tidal,
};

#[derive(Default)]
struct Editor {
    fps: u16,
    reads: Cell<usize>,
    text: String,
    ticks: usize,
    animation: Option<u32>,
}

impl App for Editor {
    fn max_redraw_fps(&self) -> u16 {
        self.reads.set(self.reads.get() + 1);
        self.fps
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        ui.text(0, 0, &self.text, Style::default())?;
        if let Some(fps) = self.animation.take() {
            assert!(ui.request_frame(fps)?);
        }
        Ok(())
    }

    fn event(&mut self, event: Event) -> Action {
        if let Event::Key {
            key: Key::Character(c),
            ..
        } = event
        {
            self.text.push(c);
            return Action::Redraw;
        }
        Action::Ignore
    }

    fn wake(&mut self) -> Action {
        Action::Redraw
    }

    fn tick(&mut self) -> Action {
        self.ticks += 1;
        Action::Redraw
    }
}

const ZERO: Duration = Duration::ZERO;
const NS: Duration = Duration::from_nanos(1);

#[test]
fn input_is_immediate_and_a_quiet_last_edit_is_drawn_once() -> Result<()> {
    let mut app = Editor {
        fps: 60,
        ..Editor::default()
    };
    let mut screen = TestScreen::new(&mut app, 4, 1, Options::default())?;
    assert!(screen.step(ZERO)?.is_some());
    screen.feed(b"ab");
    assert_eq!(screen.step(Duration::from_nanos(16_666_666))?, None);
    screen.feed(b"c");
    assert_eq!(screen.step_bytes(ZERO)?, None);
    assert_eq!(screen.app().text, "abc");
    assert_eq!(screen.snapshot()?, "    ");
    assert!(screen.step_bytes(NS)?.is_some());
    assert_eq!(screen.snapshot()?, "abc ");
    assert_eq!(screen.step(Duration::from_secs(1))?, None);
    // A late draw restarts the interval, without saving up unused turns.
    screen.feed(b"d");
    assert!(screen.step(ZERO)?.is_some());
    assert_eq!(screen.snapshot()?, "abcd");
    assert_eq!(screen.wake(), Action::Redraw);
    assert_eq!(screen.step(Duration::from_nanos(16_666_666))?, None);
    assert_eq!(screen.step(NS)?, Some(0));
    assert_eq!(screen.app().reads.get(), 1);
    Ok(())
}

#[test]
fn focus_and_resize_repaint_immediately_and_restart_the_limit() -> Result<()> {
    let mut app = Editor {
        fps: 1,
        ..Editor::default()
    };
    let mut screen = TestScreen::new(&mut app, 4, 1, Options::default())?;
    screen.step(ZERO)?;
    screen.feed(b"a");
    assert_eq!(screen.step(Duration::from_millis(500))?, None);
    screen.dispatch(Event::Focus(false));
    assert!(screen.step(ZERO)?.is_some());
    assert_eq!(screen.snapshot()?, "a   ");
    screen.dispatch(Event::Focus(true));
    assert!(screen.step(ZERO)?.is_some());
    screen.wake();
    assert_eq!(screen.step(Duration::from_millis(500))?, None);
    screen.resize(5, 1)?;
    assert!(screen.step(ZERO)?.is_some());
    screen.feed(b"b");
    screen.resize(5, 1)?;
    assert_eq!(screen.step(Duration::from_millis(999))?, None);
    assert!(screen.step(Duration::from_millis(1))?.is_some());
    assert_eq!(screen.snapshot()?, "ab   ");
    assert_eq!(screen.step(Duration::from_secs(1))?, None);
    Ok(())
}

#[test]
fn ticks_run_at_their_own_rate_while_redraws_wait() -> Result<()> {
    let mut app = Editor {
        fps: 20,
        ..Editor::default()
    };
    let interval = Duration::from_millis(10);
    let options = Options {
        tick_interval: interval,
        ..Default::default()
    };
    let mut screen = TestScreen::new(&mut app, 4, 1, options)?;
    screen.step(ZERO)?;
    for i in 2..=5 {
        assert_eq!(screen.step(interval)?, None);
        assert_eq!(screen.app().ticks, i);
    }
    assert_eq!(screen.step(interval)?, Some(0));
    assert_eq!(screen.app().ticks, 6);
    Ok(())
}

#[test]
fn one_shot_motion_obeys_the_cap_but_a_cap_never_speeds_it_up() -> Result<()> {
    for (fps, animation) in [(10, 240), (240, 10)] {
        let mut app = Editor {
            fps,
            animation: Some(animation),
            ..Editor::default()
        };
        let mut screen = TestScreen::new(&mut app, 4, 1, Options::default())?;
        screen.step(ZERO)?;
        assert_eq!(screen.step(Duration::from_millis(99))?, None);
        assert_eq!(screen.step(Duration::from_millis(1))?, Some(0));
        assert_eq!(screen.step(Duration::from_secs(1))?, None);
    }
    Ok(())
}

#[test]
fn zero_is_unlimited_and_out_of_range_values_fail_before_terminal_setup() -> Result<()> {
    let mut app = Editor::default();
    let mut screen = TestScreen::new(&mut app, 4, 1, Options::default())?;
    screen.step(ZERO)?;
    for key in b"abc" {
        screen.feed(&[*key]);
        assert!(screen.step(ZERO)?.is_some());
    }
    assert_eq!(screen.snapshot()?, "abc ");
    for fps in [241, u16::MAX] {
        let mut invalid = Editor {
            fps,
            ..Editor::default()
        };
        assert!(matches!(
            TestScreen::new(&mut invalid, 4, 1, Options::default()),
            Err(Error::InvalidTerminalOptions)
        ));
        assert_eq!(
            tidal_kit::run(&mut invalid, Options::default()),
            Err(Error::InvalidTerminalOptions)
        );
        assert!(matches!(
            SessionOptions::default().open_with_pacing(true, fps),
            Err(Error::InvalidTerminalOptions)
        ));
    }
    Ok(())
}
