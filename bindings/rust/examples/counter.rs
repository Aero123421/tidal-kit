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
        let width = ui.width();
        let mut label = format!("カウント   {}", self.0);
        if measure(&label)? > width {
            label = self.0.to_string();
            if label.len() > width as usize {
                label = "…".into();
            }
        }
        ui.text(0, 0, &label, style)?;
        if ui.height() > 1 {
            for hint in [
                "Enter / click  +1       Esc  quit",
                "Enter +1 Esc",
                "Enter Esc",
                "Esc",
            ] {
                if measure(hint)? <= width {
                    ui.text(0, 1, hint, Style::default())?;
                    break;
                }
            }
        }
        Ok(())
    }
}

fn run() -> std::result::Result<(), Box<dyn std::error::Error>> {
    const USAGE: &str = "usage: counter [--snapshot [WIDTH HEIGHT]]";
    let mut app = Counter::default();
    let options = Options {
        mouse: true,
        ..Options::default()
    };
    let mut args: Vec<_> = std::env::args_os().skip(1).collect();
    let snapshot = tidal_kit::take_snapshot_size(&mut args, (33, 2));
    match (args.as_slice(), snapshot) {
        ([], None) => run_standalone(&mut app, options)?,
        ([], Some((width, height))) => {
            let mut screen = TestScreen::new(&mut app, width, height, options)?;
            screen.step(Duration::ZERO)?;
            writeln!(io::stdout().lock(), "{}", screen.snapshot()?)?;
        }
        ([flag], None) if flag == "--help" || flag == "-h" => {
            writeln!(
                io::stdout().lock(),
                "{USAGE}\nPress Enter or click to count. Esc quits.\n\
                 --snapshot  Print a plain preview without opening a terminal (default 33 x 2, max 256 x 128)."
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

#[cfg(test)]
#[test]
fn narrow_counter_keeps_whole_numbers_and_shortcuts() -> Result<()> {
    let mut app = Counter(9);
    let mut screen = TestScreen::new(&mut app, 1, 1, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "9");
    screen.feed(b"\r");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "…");

    for (width, hint) in [
        (1, ""),
        (2, ""),
        (3, "Esc"),
        (8, "Esc"),
        (9, "Enter Esc"),
        (11, "Enter Esc"),
        (12, "Enter +1 Esc"),
        (13, "Enter +1 Esc"),
        (32, "Enter +1 Esc"),
        (33, "Enter / click  +1       Esc  quit"),
    ] {
        screen.resize(width, 2)?;
        screen.step(Duration::ZERO)?;
        let snapshot = screen.snapshot()?;
        let (label, shortcuts) = snapshot.split_once('\n').unwrap();
        let expected = match width {
            1 => "…",
            2..=12 => "10",
            _ => "カウント   10",
        };
        assert_eq!(label.trim_end(), expected, "width {width}");
        assert_eq!(shortcuts.trim_end(), hint, "width {width}");
    }
    Ok(())
}
