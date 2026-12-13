//! A filterable project list with a live Markdown preview.
use std::{
    env,
    io::{self, Write},
};
use tidal_kit::{
    run, Action, Align, App, Event, Options, PickResult, Picker, Result, Theme, Tidal, Track::*,
};

const LABELS: [&str; 4] = [
    "Build pipeline",
    "日本語ガイド",
    "Release notes",
    "Keyboard navigation",
];
const DETAILS: [&str; 4] = [
    "Run the test suite before packaging.",
    "Check the installation steps in Japanese.",
    "Summarize changes for the next release.",
    "Test focus order on the settings screen.",
];

struct Projects {
    picker: Picker,
    choice: Option<usize>,
}

impl App for Projects {
    fn event(&mut self, event: Event) -> Action {
        match self.picker.handle(event) {
            PickResult::Chosen(index) => {
                self.choice = Some(index);
                Action::Quit
            }
            PickResult::Cancelled => Action::Quit,
            PickResult::Changed | PickResult::Rejected => Action::Redraw,
            _ => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::default();
        ui.clear(theme.bg);
        let [body, footer] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
        let tracks = [Flex(2), Flex(3)];
        let [left, right] = if ui.width() < 60 {
            ui.rows(body, 1, tracks)?
        } else {
            ui.columns(body, 1, tracks)?
        };
        let list = ui.titled_panel(left, "Projects", theme)?;
        let detail = ui.titled_panel(right, "Details", theme)?;
        self.picker.draw(ui, list, true, theme)?;
        if let Some(i) = self.picker.selected() {
            let preview = format!("# {}\n\n{}", LABELS[i], DETAILS[i]);
            ui.markdown(detail, &preview, 0, theme)?;
        } else {
            ui.label(detail, "No selection", Align::Center, theme)?;
        }
        ui.label(
            footer,
            "Type to filter   ↑↓ Select   Enter Print   Esc Quit",
            Align::Center,
            theme,
        )
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut app = Projects {
        picker: Picker::new(&LABELS)?,
        choice: None,
    };
    match env::args().skip(1).collect::<Vec<_>>().as_slice() {
        [] => {
            run(
                &mut app,
                Options {
                    mouse: true,
                    ..Options::default()
                },
            )?;
            if let Some(index) = app.choice {
                writeln!(io::stdout().lock(), "{}", LABELS[index])?;
            }
        }
        [arg] if arg == "--snapshot" => {
            let mut ui = Tidal::new(80, 12)?;
            app.draw(&mut ui)?;
            write!(io::stdout().lock(), "{}", ui.snapshot()?)?;
        }
        _ => return Err("usage: projects [--snapshot]".into()),
    }
    Ok(())
}

#[cfg(test)]
#[test]
fn filter_preview_and_choose() -> Result<()> {
    use std::time::Duration;
    use tidal_kit::TestScreen;

    let mut app = Projects {
        picker: Picker::new(&LABELS)?,
        choice: None,
    };
    let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
    screen.step(Duration::ZERO)?;
    screen.feed("日本".as_bytes());
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains(DETAILS[1]));

    screen.feed(b"\r"); // Enter
    assert_eq!(screen.app().choice, Some(1));
    Ok(())
}
