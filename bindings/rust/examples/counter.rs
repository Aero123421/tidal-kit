use tidal_kit::{
    run_standalone, Action, App, Button, Event, Key, MouseKind, Options, Result, Style, Tidal,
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
        ui.text(0, 0, &format!("カウント   {}", self.0), style)?;
        if ui.height() > 1 {
            ui.text(0, 1, "Enter / click  +1       Esc  quit", Style::default())?;
        }
        Ok(())
    }
}

fn main() -> Result<()> {
    run_standalone(
        &mut Counter::default(),
        Options {
            mouse: true,
            ..Options::default()
        },
    )
}

#[cfg(test)]
#[test]
fn enter_updates_the_count() -> Result<()> {
    use std::time::Duration;
    use tidal_kit::TestScreen;

    let mut app = Counter::default();
    let mut screen = TestScreen::new(&mut app, 12, 1, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "カウント   0");

    screen.feed(b"\r"); // Enter
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "カウント   1");
    Ok(())
}
