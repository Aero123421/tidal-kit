//! A filterable project list with a live Markdown preview.
use std::{
    env,
    io::{self, Write},
};
use tidal_kit::{
    run, Action, Align, App, Bar, BarOptions, Event, Options, PickResult, Picker, Rect, Result,
    Theme, Tidal, Track::*,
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

// Sample additions and deletions, Monday through Sunday.
const WEEK: [[(u32, u32); 7]; 4] = [
    [(7, 0), (18, 6), (4, 2), (28, 13), (13, 0), (0, 0), (3, 1)],
    [(15, 3), (6, 0), (24, 7), (11, 1), (0, 0), (4, 2), (18, 0)],
    [(0, 0), (3, 1), (6, 0), (14, 6), (23, 8), (9, 0), (1, 1)],
    [(13, 6), (32, 18), (0, 0), (6, 0), (20, 2), (9, 0), (0, 0)],
];

fn activity(ui: &mut Tidal, area: Rect, used: u32, i: usize) -> Result<()> {
    if area.w < 28 || area.h < used + 5 {
        return Ok(());
    }
    let theme = Theme::DUSK;
    let bars = WEEK[i].map(|(up, down)| Bar {
        up,
        down,
        muted: false,
    });
    let added: u32 = bars.iter().map(|b| b.up).sum();
    let removed: u32 = bars.iter().map(|b| b.down).sum();
    let gap = u32::from(area.h > used + 5);
    let [_, title, chart, days] =
        ui.rows(area, 0, [Fixed(used + gap), Fixed(1), Flex(1), Fixed(1)])?;
    let file = ["build.yml", "guide.md", "notes.md", "focus.rs"][i];
    // Leave 18 cells for the longest caption even in the narrowest chart.
    let spacing = if title.w < 30 { 1 } else { 2 };
    let [caption, up, down] = ui.columns(title, spacing, [Flex(1), Fixed(4), Fixed(4)])?;
    let green = Theme {
        fg: 0x72e5bc,
        ..theme
    };
    let coral = Theme {
        fg: 0xff9195,
        ..theme
    };
    ui.label(caption, &format!("{file} · 7 days"), Align::Left, theme)?;
    ui.label(up, &format!("+{added}"), Align::Left, green)?;
    ui.label(down, &format!("−{removed}"), Align::Left, coral)?;
    let plot = ui.diverging_bars(chart, &bars, BarOptions::default())?;
    let weekdays = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"];
    let mut muted = theme;
    muted.fg = theme.muted;
    for (n, day) in weekdays.iter().enumerate() {
        if let Some(band) = plot.band(n) {
            let label = Rect::new(band.x, days.y, band.w - 1, 1);
            ui.label(label, day, Align::Center, muted)?;
        }
    }
    Ok(())
}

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
        let theme = Theme::DUSK;
        ui.clear(theme.bg);
        if ui.width() < 24 || ui.height() < 10 {
            return self.picker.draw(ui, ui.area(), true, theme);
        }
        let [body, footer] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
        let tracks = [Flex(2), Flex(3)];
        let [left, right] = if ui.width() < 60 {
            ui.rows(body, 1, tracks)?
        } else {
            ui.columns(body, 1, tracks)?
        };
        let list = ui.titled_panel(left, "Projects", theme)?;
        let mut detail = ui.titled_panel(right, "Details", theme)?;
        self.picker.draw(ui, list, true, theme)?;
        if let Some(i) = self.picker.selected() {
            if detail.w >= 43 {
                detail.x += 1;
                detail.w -= 2;
            }
            let preview = format!("# {}\n\n{}", LABELS[i], DETAILS[i]);
            let used = ui.markdown(detail, &preview, 0, theme)?;
            activity(ui, detail, used, i)?;
        } else {
            ui.label(detail, "No selection", Align::Center, theme)?;
        }
        let keys = match footer.w {
            0..=33 => "Enter Print  Esc Quit",
            34..=50 => "↑↓ Select   Enter Print   Esc Quit",
            _ => "Type to filter   ↑↓ Select   Enter Print   Esc Quit",
        };
        ui.label(footer, keys, Align::Center, theme)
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
            // A text snapshot has no background color for partial downward bars.
            ui.set_mode(tidal_kit::Mode::Mono)?;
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
    let preview = screen.snapshot()?;
    assert!(preview.contains(DETAILS[1]));
    assert!(preview.contains("guide.md · 7 days") && preview.contains("+78   −13"));

    screen.feed(b"\r"); // Enter
    assert_eq!(screen.app().choice, Some(1));
    Ok(())
}
