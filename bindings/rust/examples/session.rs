//! Watch a file without moving the host's timer or errors into App callbacks.
use std::{
    env, fs,
    time::{Duration, Instant},
};
use tidal_kit::{Event, Key, SessionOptions, SessionStep, Style};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let file = env::args_os().nth(1).ok_or("usage: session FILE")?;
    let mut size = fs::metadata(&file)?.len();
    let interval = Duration::from_millis(500);
    let mut deadline = Instant::now() + interval;
    let mut session = SessionOptions {
        standalone: true,
        ..Default::default()
    }
    .open()?;
    loop {
        match session.poll(deadline.saturating_duration_since(Instant::now()))? {
            SessionStep::Draw => {
                let mut frame = session.frame()?;
                let ui = frame.ui();
                ui.clear(0);
                ui.text(0, 0, &format!("{size} bytes   q quit"), Style::default())?;
                frame.present()?;
            }
            SessionStep::Event {
                event:
                    Event::Key {
                        key: Key::Character('q') | Key::Escape,
                        ..
                    },
                ..
            }
            | SessionStep::Done => break,
            _ => {}
        }

        // Check the host's timer even during continuous terminal input.
        if Instant::now() >= deadline {
            let next = fs::metadata(&file)?.len();
            if next != size {
                size = next;
                session.request_redraw();
            }
            deadline = Instant::now() + interval;
        }
    }
    session.close()?;
    Ok(())
}
