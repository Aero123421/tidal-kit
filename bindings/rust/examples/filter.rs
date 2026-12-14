//! Filter a growing job queue. F5 appends another batch. Enter prints a label.
use std::{
    env,
    io::{self, Write},
    time::Duration,
};
use tidal_kit::{
    run_standalone, Action, Align, App, Attrs, Error, Event, Field, FieldResult, FilterIndex, Key,
    Options, Result, Style, TerminalOptions, TestScreen, Theme, Tidal, Track::*, VirtualList,
};

struct Jobs {
    query: Field,
    labels: FilterIndex,
    hits: Vec<u32>,
    list: VirtualList,
    choice: Option<usize>,
    error: Option<Error>,
}

impl Jobs {
    fn new() -> Result<Self> {
        Ok(Self {
            query: Field::new("", FilterIndex::MAX_QUERY_BYTES)?,
            labels: FilterIndex::new(),
            hits: Vec::new(),
            list: VirtualList::default(),
            choice: None,
            error: None,
        })
    }

    fn selected(&self) -> Option<usize> {
        self.list.selected().map(|row| self.hits[row] as usize)
    }

    fn refresh(&mut self, first: usize) -> Result<()> {
        let previous = self.selected();
        let mut buffer = [0; FilterIndex::MAX_QUERY_BYTES];
        let query = self.query.text_into(&mut buffer)?;
        // Only appending with an unchanged query can keep the old hits.
        let keep = if first == 0 { 0 } else { self.list.len() };
        let added = self
            .labels
            .filter_from_into(query, first, &mut self.hits[keep..])?;
        let count = keep + added;
        self.list.set_len(count);
        // IDs stay sorted. Only the first count slots describe this query.
        let row = previous.and_then(|id| self.hits[..count].binary_search(&(id as u32)).ok());
        self.list.select(row.unwrap_or(0));
        Ok(())
    }

    fn append(&mut self, count: usize) -> Result<()> {
        let tasks = ["Package API", "Check CAFÉ", "Publish 日本語", "Sync docs"];
        let start = self.labels.len();
        self.labels.extend(
            (start..start + count).map(|i| format!("#{:06}  {}", i + 1, tasks[i % tasks.len()])),
        )?;
        self.hits.resize(self.labels.len(), 0);
        self.refresh(start)
    }

    fn input(&mut self, event: Event) -> Result<Action> {
        match self.query.handle(event)? {
            FieldResult::Edited => self.refresh(0)?,
            FieldResult::Submitted => {
                self.choice = self
                    .list
                    .activation_index()
                    .map(|row| self.hits[row] as usize);
                if self.choice.is_some() {
                    return Ok(Action::Quit);
                }
            }
            FieldResult::Cancelled => return Ok(Action::Quit),
            FieldResult::Moved | FieldResult::Rejected => {}
            FieldResult::Ignored => match event {
                Event::Key {
                    key: Key::Function(5),
                    mods,
                } if mods == Default::default() && self.labels.len() < 100_000 => {
                    self.append(10_000)?
                }
                _ if self.list.handle(event) => {}
                _ => return Ok(Action::Ignore),
            },
        }
        Ok(Action::Redraw)
    }
}

impl App for Jobs {
    fn focused_input(&self) -> bool {
        true
    }

    fn event(&mut self, event: Event) -> Action {
        self.input(event).unwrap_or_else(|error| {
            self.error = Some(error);
            Action::Quit
        })
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::HIGH_CONTRAST_DARK;
        ui.clear(theme.bg);
        let rejected = self.query.state()?.rejected;
        let footer = u32::from(ui.height() >= 3 || (ui.height() == 2 && rejected));
        let [search, rows, status] = ui.rows(ui.area(), 0, [Fixed(1), Flex(1), Fixed(footer)])?;
        let active = ui.frame_info().map_or(true, |frame| frame.focused);
        self.query.draw(ui, search, "Filter jobs", active, theme)?;
        self.list.draw(ui, rows, |ui, row, i, selected| {
            let label = self
                .labels
                .get(self.hits[i] as usize)
                .expect("stored UTF-8");
            let mut style = Style::new(theme.fg, theme.bg);
            if selected {
                style.attrs = if active {
                    Attrs::REVERSE
                } else {
                    Attrs::UNDERLINE
                };
                ui.fill(row, ' ', style);
                ui.text(row.x, row.y, ">", style)?;
            }
            if row.w > 2 {
                ui.text_clipped(row.x + 2, row.y, row.w - 2, label, style)?;
            }
            Ok(())
        })?;
        if self.list.is_empty() {
            ui.label(rows, "No matches", Align::Left, theme)?;
        }
        if rejected {
            return ui.label(
                status,
                "! Rejected   Edit before choosing",
                Align::Left,
                theme,
            );
        }
        if status.w < 48 {
            return ui.label(status, "↑↓ Move  Enter Print  Esc Quit", Align::Left, theme);
        }
        let load = if self.labels.len() < 100_000 && status.w >= 68 {
            "   F5 Load more"
        } else {
            ""
        };
        let help = format!(
            "{} of {}   ↑↓ Move   Enter Print   Esc Quit{load}",
            self.list.len(),
            self.labels.len()
        );
        ui.label(status, &help, Align::Left, theme)
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let mut jobs = Jobs::new()?;
    jobs.append(10_000)?;
    match env::args_os().skip(1).collect::<Vec<_>>().as_slice() {
        [] => {
            run_standalone(
                &mut jobs,
                Options {
                    mouse: true,
                    terminal: TerminalOptions {
                        controlling_tty: true,
                        inline_rows: 0,
                    },
                    ..Default::default()
                },
            )?;
            if let Some(error) = jobs.error {
                return Err(error.into());
            }
            if let Some(label) = jobs.choice.and_then(|i| jobs.labels.get(i)) {
                writeln!(io::stdout().lock(), "{label}")?;
            }
        }
        [arg] if arg == "--snapshot" => {
            let mut screen = TestScreen::new(&mut jobs, 72, 10, Options::default())?;
            screen.paste("café".as_bytes());
            screen.step(Duration::ZERO)?;
            write!(io::stdout().lock(), "{}", screen.snapshot()?)?;
        }
        _ => return Err("usage: filter [--snapshot]".into()),
    }
    Ok(())
}

#[test]
fn append_during_filter_and_reject_before_submit() -> Result<()> {
    let mut jobs = Jobs::new()?;
    jobs.append(10_000)?;
    let mut screen = TestScreen::new(&mut jobs, 72, 10, Options::default())?;
    screen.step(Duration::ZERO)?;
    screen.paste("café".as_bytes());
    screen.feed(b"\x1b[B\x1b[15~");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.app().selected(), Some(5));
    assert!(screen.snapshot()?.contains("5000 of 20000"));
    assert!(screen
        .cell_at(0, 2)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::REVERSE));
    let cursor = screen.text_cursor().unwrap();
    screen.feed(b"\x1b[Ostray\r");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.text_cursor(), None);
    assert!(!screen.finished() && screen.app().selected() == Some(5));
    assert!(!screen
        .cell_at(0, 2)
        .unwrap()
        .style
        .attrs
        .contains(Attrs::REVERSE));
    screen.feed(b"\x1b[I");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.text_cursor(), Some(cursor));
    screen.resize(28, 6)?;
    screen.paste(b"bad\r\ninput");
    screen.feed(b"\r");
    screen.step(Duration::ZERO)?;
    assert!(!screen.finished());
    assert!(screen.snapshot()?.contains("! Rejected"));
    screen.feed(b"\x15\r"); // Ctrl+U, Enter
    assert!(screen.finished());
    assert_eq!(screen.app().choice, Some(5));
    Ok(())
}

#[test]
fn stale_click_blocks_enter_until_repaint() -> Result<()> {
    let mut jobs = Jobs::new()?;
    jobs.append(40)?;
    let mut screen = TestScreen::new(
        &mut jobs,
        72,
        10,
        Options {
            mouse: true,
            ..Default::default()
        },
    )?;
    screen.step(Duration::ZERO)?;
    screen.paste("café".as_bytes());
    screen.feed(b"\x1b[<0;4;5M\r");
    assert!(!screen.finished());
    assert_eq!(screen.app().choice, None);
    screen.step(Duration::ZERO)?;
    screen.feed(b"\x1b[<0;4;5M\r");
    assert!(screen.finished());
    assert_eq!(screen.app().choice, Some(13));
    Ok(())
}

#[test]
fn keyboard_burst_can_select_before_repaint() -> Result<()> {
    let mut jobs = Jobs::new()?;
    jobs.append(40)?;
    let mut screen = TestScreen::new(&mut jobs, 72, 10, Options::default())?;
    screen.step(Duration::ZERO)?;
    screen.paste("café".as_bytes());
    screen.feed(b"\x1b[B\x1b[B\x1b[A\r");
    assert!(screen.finished());
    assert_eq!(screen.app().choice, Some(5));
    Ok(())
}

#[test]
fn hidden_rows_cannot_submit_and_a_second_line_prioritizes_results() -> Result<()> {
    let mut jobs = Jobs::new()?;
    jobs.append(40)?;
    let mut screen = TestScreen::new(&mut jobs, 44, 1, Options::default())?;
    screen.step(Duration::ZERO)?;
    screen.feed(b"\x1b[B\r");
    assert!(!screen.finished());
    assert_eq!(screen.app().choice, None);
    screen.resize(44, 2)?;
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("#000002"));
    screen.paste(b"bad\ninput");
    screen.feed(b"\r");
    screen.step(Duration::ZERO)?;
    assert!(!screen.finished());
    assert!(screen.snapshot()?.contains("! Rejected"));
    screen.feed(b"c\r");
    assert!(!screen.finished()); // The warning still occupies the result row.
    screen.step(Duration::ZERO)?;
    screen.feed(b"\r");
    assert_eq!(screen.app().choice, Some(1));
    Ok(())
}
