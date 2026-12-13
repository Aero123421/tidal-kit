//! Kick off a CPU-bound job on Enter. No periodic ticks or shared UI state.
use std::{
    env,
    io::{self, IsTerminal, Write},
    sync::mpsc::{sync_channel, Receiver, SyncSender},
    thread,
};
use tidal_kit::{
    run_standalone_with_waker, Action, Align, App, Event, Key, Options, Result, Theme, Tidal, Waker,
};

const LIMIT: u32 = 100_000;
const CAPACITY: usize = 8;

#[derive(Default)]
struct Progress {
    through: u32,
    primes: u32,
}

fn count_primes(mut publish: impl FnMut(Progress) -> Result<bool>) -> Result<()> {
    let mut primes = 0;
    for n in 2..=LIMIT {
        if (2..).take_while(|d| d * d <= n).all(|d| n % d != 0) {
            primes += 1;
        }
        if n % 1000 == 0 && !publish(Progress { through: n, primes })? {
            break; // The UI closed the channel.
        }
    }
    Ok(())
}

struct Counter {
    start: Option<SyncSender<()>>,
    inbox: Receiver<Progress>,
    latest: Progress,
    exit_on_done: bool,
}

impl Counter {
    fn status(&self) -> String {
        if self.start.is_some() {
            return "Ready   Enter count primes   Esc quit".into();
        }
        let phase = if self.latest.through == LIMIT {
            "Done"
        } else {
            "In progress"
        };
        format!(
            "{phase}   {} primes through {}",
            self.latest.primes, self.latest.through
        )
    }
}

impl App for Counter {
    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key {
                key: Key::Escape | Key::Character('q'),
                ..
            } => Action::Quit,
            Event::Key {
                key: Key::Enter, ..
            } => {
                if let Some(start) = self.start.take() {
                    // The one-slot channel is empty and used only once.
                    if start.try_send(()).is_err() {
                        return Action::Quit;
                    }
                    return Action::Redraw;
                }
                Action::Ignore
            }
            _ => Action::Ignore,
        }
    }

    fn wake(&mut self) -> Action {
        // One wake can represent the entire queue. Limit work per turn so
        // newly arriving progress never crowds out keyboard input.
        let Some(update) = self.inbox.try_iter().take(CAPACITY).last() else {
            return Action::Ignore;
        };
        self.latest = update;
        if self.exit_on_done && self.latest.through == LIMIT {
            Action::Quit
        } else {
            Action::Redraw
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::default();
        ui.clear(theme.bg);
        ui.label(ui.area(), &self.status(), Align::Left, theme)
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let exit_on_done = match env::args_os().skip(1).collect::<Vec<_>>().as_slice() {
        [] => false,
        [arg] if arg == "--exit-on-done" => true,
        [arg] if arg == "--help" => {
            writeln!(io::stdout().lock(), "usage: worker [--exit-on-done]\nEnter starts the count. Esc or q quits. --exit-on-done prints the result and exits when done.")?;
            return Ok(());
        }
        _ => return Err("usage: worker [--exit-on-done]".into()),
    };

    let signal = Waker::new()?;
    let worker_signal = signal.clone();
    let (start, ready) = sync_channel(1);
    let (outbox, inbox) = sync_channel(CAPACITY);
    let worker = thread::spawn(move || {
        if ready.recv().is_err() {
            return Ok(());
        }
        count_primes(|update| {
            if outbox.send(update).is_err() {
                return Ok(false);
            }
            worker_signal.notify()?;
            Ok(true)
        })
    });

    let mut app = Counter {
        start: Some(start),
        inbox,
        latest: Progress::default(),
        exit_on_done,
    };
    let mut options = Options::default();
    options.terminal.controlling_tty = exit_on_done && !io::stdout().is_terminal();
    let result = run_standalone_with_waker(&mut app, options, &signal);
    let output = (exit_on_done && app.latest.through == LIMIT).then(|| app.status());
    // Release a worker waiting for Enter or blocked on a full queue before joining.
    drop(app);
    worker.join().map_err(|_| "worker panicked")??;
    result?;
    if let Some(line) = output {
        writeln!(io::stdout().lock(), "{line}")?;
    }
    Ok(())
}

#[cfg(test)]
#[test]
fn idle_start_coalesced_progress_and_completion_while_unfocused() -> Result<()> {
    use std::time::Duration;
    use tidal_kit::TestScreen;
    for exit_on_done in [true, false] {
        let (start, ready) = sync_channel(1);
        let (outbox, inbox) = sync_channel(CAPACITY);
        let mut app = Counter {
            start: Some(start),
            inbox,
            latest: Progress::default(),
            exit_on_done,
        };
        let mut screen = TestScreen::new(&mut app, 52, 2, Options::default())?;
        screen.step(Duration::ZERO)?;
        assert!(screen.snapshot()?.contains("Ready"));
        screen.paste(b"\rq");
        assert_eq!(screen.step(Duration::MAX)?, None);
        screen.dispatch(Event::Focus(false));
        screen.feed(b"\r\r");
        ready.try_recv().unwrap();
        screen.step(Duration::ZERO)?;
        assert!(screen.snapshot()?.contains("In progress"));
        count_primes(|update| {
            let through = update.through;
            outbox.try_send(update).unwrap();
            if through % 4000 == 0 {
                screen.wake();
                screen.step(Duration::ZERO)?;
            }
            Ok(true)
        })?;
        assert_eq!(screen.app().latest.primes, 9592);
        assert_eq!(screen.finished(), exit_on_done);
        if !exit_on_done {
            assert!(screen.snapshot()?.contains("Done   9592"));
            screen.feed(b"q");
            assert!(screen.finished());
        }
    }
    Ok(())
}
