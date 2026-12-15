use std::io::{self, Write};
use std::time::Duration;
use tidal_kit::{
    Action, App, Button, Event, Key, MouseKind, Options, Result, Style, TerminalOptions,
    TestScreen, Tidal,
};

#[derive(Default)]
struct Picker {
    json: bool,
    confirmed: bool,
}

impl App for Picker {
    fn focused_input(&self) -> bool {
        true
    }

    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key {
                key: Key::Right, ..
            } => self.json = true,
            Event::Mouse {
                kind: MouseKind::Press,
                button: Button::Left,
                x: 1,
                y: 0,
                ..
            } => self.json = false,
            Event::Key {
                key: Key::Enter, ..
            } => self.confirmed = true,
            _ => return Action::Ignore,
        }
        Action::Redraw
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let (title, file) = if self.json {
            (" CSV   *JSON", "東京.json")
        } else {
            ("*CSV    JSON", "東京.csv")
        };
        let prefix = if self.confirmed { "Use " } else { "" };
        ui.clear(0);
        ui.text(0, 0, title, Style::default())?;
        ui.text(0, 1, &format!("{prefix}{file}"), Style::default())?;
        Ok(())
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut out = io::stdout().lock();
    for inline_rows in [0, 2] {
        let mut app = Picker::default();
        let options = Options {
            mouse: inline_rows == 0,
            terminal: TerminalOptions {
                inline_rows,
                ..Default::default()
            },
            ..Default::default()
        };
        let mut screen = TestScreen::new(&mut app, 16, 4, options)?;
        let mut snapshot = |s: &mut TestScreen<'_, Picker>| -> std::result::Result<(), Box<dyn std::error::Error>> {
            s.step(Duration::ZERO)?;
            write!(out, "{}\0", s.snapshot()?)?;
            Ok(())
        };
        snapshot(&mut screen)?;
        screen.feed(b"\x1b[");
        screen.feed(b"C");
        screen.feed(b"\x1b[O\r\x1b[I");
        screen.feed(b"\x1b[200~\r\x1b[201~");
        snapshot(&mut screen)?;
        screen.feed(b"\x1b[<0;2;1");
        screen.resize(14, 3)?;
        snapshot(&mut screen)?;
        screen.feed(b"M\r\n");
        screen.feed(b"\x1b[<0;2;1m\r\n");
        snapshot(&mut screen)?;
        screen.feed(b"\x1b[<0;2;1M\x1b[<0;2;1m");
        snapshot(&mut screen)?;
        screen.feed(b"\r");
        snapshot(&mut screen)?;
        screen.feed(b"\x03\x1b[C");
        screen.step(Duration::ZERO)?;
        assert!(screen.finished() && screen.app().confirmed);
        write!(out, "{}\0", if screen.app().json { "JSON" } else { "CSV" })?;
    }
    Ok(())
}
