use std::{thread, time::Duration};
use tidal_kit::{Action, App, Error, Event, Options, Result, TestScreen, Tidal, Waker};

#[test]
fn producers_can_share_the_signal_without_a_terminal() -> Result<()> {
    fn shareable<T: Send + Sync + Clone>() {}
    shareable::<Waker>();
    let signal = Waker::new()?;
    thread::scope(|scope| {
        for _ in 0..4 {
            let sender = signal.clone();
            scope.spawn(move || {
                for _ in 0..4096 {
                    sender.notify().unwrap();
                }
            });
        }
        drop(signal);
    });
    Ok(())
}

#[test]
fn manual_wake_respects_actions_focus_and_final_state() -> Result<()> {
    #[derive(Default)]
    struct Probe(u32);
    impl App for Probe {
        fn event(&mut self, _: Event) -> Action {
            Action::Ignore
        }
        fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
            ui.clear(0);
            ui.text(0, 0, &self.0.to_string(), Default::default())?;
            Ok(())
        }
        fn wake(&mut self) -> Action {
            self.0 += 1;
            match self.0 {
                1 => Action::Ignore,
                2 => Action::Redraw,
                _ => Action::Quit,
            }
        }
    }
    let mut app = Probe::default();
    let mut screen = TestScreen::new(&mut app, 1, 1, Options::default())?;
    screen.dispatch(Event::Focus(false));
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.wake(), Action::Ignore);
    assert_eq!(screen.step(Duration::MAX)?, None);
    assert_eq!(screen.wake(), Action::Redraw);
    assert_eq!(screen.snapshot()?, "0");
    assert!(screen.step(Duration::ZERO)?.unwrap() > 0);
    assert_eq!(screen.snapshot()?, "2");
    assert_eq!(screen.wake(), Action::Quit);
    assert!(screen.finished());
    assert_eq!(screen.wake(), Action::Quit);
    assert_eq!(screen.app().0, 3);
    assert_eq!(screen.step(Duration::MAX)?, None);
    drop(screen);
    let signal = Waker::new()?;
    assert_eq!(
        tidal_kit::run_with_waker(
            &mut app,
            Options {
                tick_interval: Duration::MAX,
                ..Options::default()
            },
            &signal
        ),
        Err(Error::InvalidInterval)
    );
    Ok(())
}
