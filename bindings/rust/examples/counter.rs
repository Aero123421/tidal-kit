use std::io::{self, Write};
use std::time::Duration;
use tidal_kit::{
    measure, run_standalone, Action, App, Button, Event, Key, MouseKind, Options, Result, Style,
    TestScreen, Tidal,
};

#[derive(Default)]
struct Counter(u64);

impl App for Counter {
    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key {
                key: Key::Escape, ..
            } => return Action::Quit,
            Event::Key {
                key: Key::Enter, ..
            }
            | Event::Mouse {
                button: Button::Left,
                kind: MouseKind::Press,
                ..
            } => {
                self.0 = self.0.saturating_add(1);
                Action::Redraw
            }
            _ => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let style = Style::new(0x69e1e5, 0x0b0e18);
        ui.clear(style.bg);
        let mut label = format!("カウント   {}", self.0);
        if measure(&label)? > ui.width() {
            label = self.0.to_string();
        }
        ui.text(0, 0, &label, style)?;
        if ui.height() > 1 {
            let hint = match ui.width() {
                0..=11 => "Esc",
                12..=32 => "Enter +1 Esc",
                _ => "Enter / click  +1       Esc  quit",
            };
            ui.text(0, 1, hint, Style::default())?;
        }
        Ok(())
    }
}

fn run() -> std::result::Result<(), Box<dyn std::error::Error>> {
    const USAGE: &str = "usage: counter [--snapshot]";
    let mut app = Counter::default();
    let options = Options {
        mouse: true,
        ..Options::default()
    };
    let mut args = std::env::args_os().skip(1);
    match (args.next(), args.next()) {
        (None, None) => run_standalone(&mut app, options)?,
        (Some(flag), None) if flag == "--snapshot" => {
            let mut screen = TestScreen::new(&mut app, 33, 2, options)?;
            screen.step(Duration::ZERO)?;
            writeln!(io::stdout().lock(), "{}", screen.snapshot()?)?;
        }
        (Some(flag), None) if flag == "--help" || flag == "-h" => {
            writeln!(
                io::stdout().lock(),
                "{USAGE}\nPress Enter or click to count. Esc quits.\n\
                 --snapshot  Print a plain preview without opening a terminal."
            )?;
        }
        _ => return Err(USAGE.into()),
    }
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
#[test]
fn enter_updates_the_count() -> Result<()> {
    let mut app = Counter::default();
    let mut screen = TestScreen::new(&mut app, 12, 1, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "カウント   0");

    screen.feed(b"\r"); // Enter
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "カウント   1");

    screen.resize(4, 2)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "1   \nEsc ");
    screen.resize(12, 2)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "カウント   1\nEnter +1 Esc");
    Ok(())
}
