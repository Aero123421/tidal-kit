//! Compose a multiline message and write its exact bytes after terminal cleanup.
use std::{
    env,
    io::{self, IsTerminal, Write},
    time::Duration,
};
use tidal_kit::{
    run_standalone, Action, Align, App, DesignPart, DesignSystem, EditResult, Event, Hint,
    HintStyle, Key, Options, Rect, Result, SubmissionState, TestScreen, TextArea, Theme,
    ThemePreset, Tidal, Track::*, Wrap,
};

struct Compose {
    editor: TextArea,
    output: Option<Result<String>>,
    focused: bool,
}

impl Compose {
    fn new() -> Result<Self> {
        Ok(Self {
            editor: TextArea::new("", 65_536)?,
            output: None,
            focused: true,
        })
    }
}

impl App for Compose {
    // Ignore stray edits and Ctrl+S while the terminal reports lost focus.
    fn focused_input(&self) -> bool {
        true
    }

    fn event(&mut self, event: Event) -> Action {
        if let Event::Focus(focused) = event {
            self.focused = focused;
        }
        if let Event::Key { key, mods } = event {
            if key == Key::Escape {
                return Action::Quit;
            }
            if key == Key::Function(2) && mods == Default::default() {
                self.editor.acknowledge_rejection();
                return Action::Redraw;
            }
            if key == Key::Character('s') && mods.ctrl && !mods.alt && !mods.shift {
                self.output = self.editor.submission().transpose();
                return if self.output.is_some() {
                    Action::Quit
                } else {
                    Action::Redraw
                };
            }
        }
        match self.editor.handle(event) {
            Ok(EditResult::Ignored) => return Action::Ignore,
            Ok(_) => {}
            Err(error) => {
                self.output = Some(Err(error));
                return Action::Quit;
            }
        }
        Action::Redraw
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::preset(ThemePreset::Harbor)?;
        ui.clear(theme.bg);
        let [body, footer] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
        if ui.height() == 1 && self.editor.submission_state() != SubmissionState::Rejected {
            return self.editor.draw(ui, footer, self.focused, theme);
        }
        let inner = if body.h >= 3 && body.w >= 5 {
            ui.titled_panel(body, "Compose", theme)?
        } else {
            body
        };
        self.editor.draw(ui, inner, self.focused, theme)?;
        draw_footer(ui, footer, self.editor.submission_state(), theme)
    }
}

fn draw_footer(ui: &mut Tidal, row: Rect, state: SubmissionState, theme: Theme) -> Result<()> {
    let w = row.w;
    let mut style = HintStyle::themed(theme);
    match state {
        SubmissionState::Ready => {
            style.alignment = Align::Center;
            style.gap = if w >= 43 { 3 } else { 2 };
            let submit = if (6..10).contains(&w) { "^S" } else { "Ctrl+S" };
            let items = [
                Hint {
                    priority: 2,
                    ..Hint::new(submit, if w >= 17 { "Submit" } else { "" })
                },
                Hint::new("Enter", if w >= 39 { "New line" } else { "Newline" }),
                Hint {
                    priority: 1,
                    compact: Some(""),
                    ..Hint::new("Esc", "Cancel")
                },
            ];
            ui.hints(row, &items, style)?;
        }
        SubmissionState::PendingPaste => {
            let text = if w >= 8 { "Pasting…" } else { "…" };
            ui.label_style(row, text, Align::Left, style.label)?;
        }
        SubmissionState::Rejected => {
            let system = DesignSystem {
                theme: Some(theme),
                ..Default::default()
            };
            let warning = system.style(DesignPart::Warning, Default::default())?;
            ui.text(row.x, row.y, "!", warning)?;
            if w <= 2 {
                return Ok(());
            }
            let reason = match w {
                38.. => "Input rejected  Edit or ",
                32.. => "Rejected  Edit or ",
                19.. => "Rejected  ",
                _ => "",
            };
            let x = 2 + ui.text(
                row.x + 2,
                row.y,
                reason,
                tidal_kit::Style::new(theme.fg, theme.bg),
            )?;
            let keep = match w {
                51.. => "Keep draft",
                9.. => "Keep",
                _ => "",
            };
            let keys = [
                Hint::new("F2", keep),
                Hint::new("Esc", if w >= 51 { "Cancel" } else { "" }),
            ];
            let actions = Rect::new(row.x + x, row.y, w - x, 1);
            style.gap = w; // Align Esc with the right edge.
            ui.hints(actions, &keys[..if w >= 24 { 2 } else { 1 }], style)?;
        }
        SubmissionState::Invalid => return Err(tidal_kit::Error::TextArea),
    }
    Ok(())
}

const USAGE: &str = "usage: compose [--snapshot] [--wrap=word|glyph|prose]
Enter inserts a line. Ctrl+S prints the exact draft. Esc cancels.
After rejected input, edit or press F2 to keep the draft (64 KiB max).
Long lines scroll horizontally by default. Wrapping adds no newlines.
  --wrap=word   Prefer breaks after spaces and tabs.
  --wrap=glyph  Break at grapheme boundaries.
  --wrap=prose  Prefer word and East Asian punctuation breaks.
  --snapshot    Print a 60 x 12 sample without opening a terminal.";

const SAMPLE: &str = "Release notes\n日本語のガイド";
const PARAGRAPHS: &str = "\n\n\
    The editor now wraps long sentences as you resize the terminal. Saving keeps the original line breaks.\n\n\
    入力中の文章は画面の幅に合わせて折り返されます。保存した文章には改行が追加されません。";

fn run() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut snapshot = false;
    let mut wrap = None;
    let mut args = env::args_os().skip(1);
    while let Some(arg) = args.next() {
        match arg.to_str() {
            Some("--snapshot") if !snapshot => snapshot = true,
            Some("--wrap=word") if wrap.is_none() => wrap = Some(Wrap::Word),
            Some("--wrap=glyph") if wrap.is_none() => wrap = Some(Wrap::Glyph),
            Some("--wrap=prose") if wrap.is_none() => wrap = Some(Wrap::Prose),
            Some("--help" | "-h") if !snapshot && wrap.is_none() && args.len() == 0 => {
                writeln!(io::stdout().lock(), "{USAGE}")?;
                return Ok(());
            }
            _ => return Err(USAGE.into()),
        }
    }
    let mut app = Compose::new()?;
    app.editor.set_wrap(wrap)?;
    let mut options = Options {
        mouse: true,
        ..Options::default()
    };
    if snapshot {
        app.editor.set(SAMPLE)?;
        if wrap.is_some() {
            app.editor.insert(PARAGRAPHS)?;
        }
        let mut screen = TestScreen::new(&mut app, 60, 12, options)?;
        screen.step(Duration::ZERO)?;
        io::stdout()
            .lock()
            .write_all(screen.snapshot()?.as_bytes())?;
    } else {
        options.terminal.controlling_tty =
            !io::stdin().is_terminal() || !io::stdout().is_terminal();
        run_standalone(&mut app, options)?;
        if let Some(text) = app.output {
            io::stdout().lock().write_all(text?.as_bytes())?;
        }
    }
    // Drafts and snapshots can end without a newline. Report buffered write failures.
    io::stdout().flush()?;
    Ok(())
}

fn main() {
    if let Err(error) = run() {
        eprintln!("{error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn commands_do_not_end_an_unfinished_paste() -> Result<()> {
        let mut app = Compose::new()?;
        app.event(Event::PasteBegin);
        app.event(Event::PasteByte(b'x'));
        app.event(Event::Key {
            key: Key::Function(2),
            mods: Default::default(),
        });
        let submit = Event::Key {
            key: Key::Character('s'),
            mods: tidal_kit::Modifiers {
                ctrl: true,
                ..Default::default()
            },
        };
        assert_eq!(app.event(submit), Action::Redraw);
        assert!(app.output.is_none());
        assert_eq!(app.editor.submission_state(), SubmissionState::PendingPaste);
        for (width, expected) in [(1, "…"), (8, "Pasting…")] {
            let mut ui = Tidal::new(width, 2)?;
            app.draw(&mut ui)?;
            assert!(ui.snapshot()?.ends_with(expected));
        }
        app.event(Event::PasteEnd);
        assert_eq!(app.event(submit), Action::Quit);
        assert_eq!(app.output.transpose()?.as_deref(), Some("x"));
        Ok(())
    }

    #[test]
    fn rejected_input_requires_edit_or_explicit_keep() -> Result<()> {
        for (recovery, expected) in [
            (&b"\x1bOQ"[..], Some("abc")),
            (&b"!"[..], Some("abc!")),
            (&b"\x1b"[..], None),
        ] {
            let mut app = Compose::new()?;
            let mut screen = TestScreen::new(&mut app, 60, 6, Options::default())?;
            screen.feed(b"abc");
            screen.paste(b"bad\x00");
            screen.feed(b"\x13\x1b[D\x1b[C\x13");
            screen.paste(b"");
            for (width, expected) in [
                (1, "!"),
                (12, "! F2 Keep"),
                (24, "! Rejected  F2 Keep  Esc"),
            ] {
                screen.resize(width, 1)?;
                screen.step(Duration::ZERO)?;
                assert!(screen.snapshot()?.contains(expected));
            }
            assert!(!screen.finished());
            screen.feed(recovery);
            screen.timeout();
            if let Some(text) = expected {
                screen.step(Duration::ZERO)?;
                assert!(!screen.finished());
                assert!(screen.snapshot()?.contains(text));
                screen.feed(b"\x13");
            }
            assert!(screen.finished());
            assert_eq!(app.output.transpose()?.as_deref(), expected);
        }
        Ok(())
    }

    #[test]
    fn submit_or_cancel_only_on_keys() -> Result<()> {
        for exit in [0x13, 0x1b, 0x03] {
            let mut app = Compose::new()?;
            let mut screen = TestScreen::new(&mut app, 40, 8, Options::default())?;
            screen.feed(b"\x1b[Ostray\x13\x1b[I");
            assert!(!screen.finished());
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
