//! Compose a multiline message and write its exact bytes after terminal cleanup.
use std::{
    env,
    io::{self, IsTerminal, Write},
    time::Duration,
};
use tidal_kit::{
    run, Action, Align, App, EditResult, Event, Key, Options, Result, TestScreen, TextArea, Theme,
    Tidal, Track::*,
};

struct Compose {
    editor: TextArea,
    output: Option<Result<String>>,
    focused: bool,
    rejected: bool,
}

impl Compose {
    fn new() -> Result<Self> {
        Ok(Self {
            editor: TextArea::new("", 65_536)?,
            output: None,
            focused: true,
            rejected: false,
        })
    }
}

impl App for Compose {
    fn event(&mut self, event: Event) -> Action {
        if let Event::Focus(focused) = event {
            self.focused = focused;
        }
        if let Event::Key { key, mods } = event {
            if key == Key::Escape {
                return Action::Quit;
            }
            if key == Key::Character('s') && mods.ctrl && !mods.alt && !mods.shift {
                self.output = Some(self.editor.text());
                return Action::Quit;
            }
        }
        match self.editor.handle(event) {
            Ok(EditResult::Ignored) => Action::Ignore,
            Ok(change) => {
                self.rejected = change == EditResult::Rejected;
                Action::Redraw
            }
            Err(error) => {
                self.output = Some(Err(error));
                Action::Quit
            }
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::HIGH_CONTRAST_DARK;
        ui.clear(theme.bg);
        let [body, footer] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
        let inner = ui.titled_panel(body, "Compose", theme)?;
        self.editor.draw(ui, inner, self.focused, theme)?;
        let help = footer_hint(footer.w, self.rejected);
        ui.label(footer, help, Align::Center, theme)
    }
}

fn footer_hint(width: u32, rejected: bool) -> &'static str {
    // These labels are ASCII, so each byte takes one cell.
    let hints: &[&str] = if rejected {
        &[
            "Input rejected   Plain UTF-8 up to 64 KiB",
            "Input rejected  64 KiB max",
            "Input rejected",
            "Rejected",
        ]
    } else {
        &[
            "Ctrl+S Submit   Enter New line   Esc Cancel",
            "Ctrl+S Submit  Enter Newline  Esc",
            "Ctrl+S Submit  Esc Cancel",
            "Ctrl+S Esc",
            "^S Esc",
        ]
    };
    hints
        .iter()
        .copied()
        .find(|hint| hint.len() <= width as usize)
        .unwrap_or(if rejected { "Error" } else { "Esc" })
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut app = Compose::new()?;
    let mut options = Options {
        mouse: true,
        ..Options::default()
    };
    match env::args().skip(1).collect::<Vec<_>>().as_slice() {
        [] => {
            options.terminal.controlling_tty =
                cfg!(any(target_os = "linux", target_os = "macos")) && !io::stdout().is_terminal();
            run(&mut app, options)?;
            if let Some(text) = app.output {
                io::stdout().lock().write_all(text?.as_bytes())?;
            }
        }
        [arg] if arg == "--snapshot" => {
            let mut screen = TestScreen::new(&mut app, 60, 12, options)?;
            screen.paste("Release notes\n日本語のガイド".as_bytes());
            screen.step(Duration::ZERO)?;
            io::stdout()
                .lock()
                .write_all(screen.snapshot()?.as_bytes())?;
        }
        _ => return Err("usage: compose [--snapshot]".into()),
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn submit_or_cancel_only_on_keys() -> Result<()> {
        for exit in [0x13, 0x1b, 0x03] {
            let mut app = Compose::new()?;
            let mut screen = TestScreen::new(&mut app, 40, 8, Options::default())?;
            screen.paste(b"bad\x13\x1b\x03");
            assert!(!screen.finished());
            screen.feed("abc\r日".as_bytes());
            screen.feed(&[exit]);
            screen.timeout();
            assert!(screen.finished());
            let expected = (exit == 0x13).then_some("abc\n日");
            assert_eq!(app.output.transpose()?.as_deref(), expected);
        }
        Ok(())
    }
}
