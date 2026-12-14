//! Browse a TSV queue or 100,000 generated jobs. Format only the visible rows.
use std::{
    borrow::Cow,
    env,
    io::{self, IsTerminal, Read, Write},
    time::Duration,
};
use tidal_kit::{
    run_standalone, Action, Align, App, Attrs, Event, Hint, HintStyle, Key, Modifiers, Options,
    Rect, Result, Style, TerminalOptions, TestScreen, Theme, Tidal, Track::*, VirtualList,
};

const MAX_ROWS: usize = 100_000;
const MAX_BYTES: usize = 16 << 20;
const USAGE: &str = "usage: jobs [--tsv] [--snapshot]";
type Record<'a> = [&'a str; 3];

fn read_tsv(input: impl Read) -> std::result::Result<Vec<u8>, &'static str> {
    let mut bytes = Vec::new();
    input
        .take((MAX_BYTES + 1) as u64)
        .read_to_end(&mut bytes)
        .map_err(|_| "could not read UTF-8 TSV input")?;
    Ok(bytes)
}

// Validate each field in place so malformed UTF-8 can be traced to its row and column.
fn parse_tsv(input: &[u8]) -> std::result::Result<Vec<Record<'_>>, String> {
    if input.is_empty() || input.len() > MAX_BYTES {
        return Err("expected 1 byte to 16 MiB of TSV input".into());
    }
    let mut records = Vec::new();
    for raw in input.split_inclusive(|&b| b == b'\n') {
        if records.len() == MAX_ROWS {
            return Err("expected at most 100000 jobs".into());
        }
        let row = records.len() + 1;
        let line = raw
            .strip_suffix(b"\r\n")
            .or_else(|| raw.strip_suffix(b"\n"))
            .unwrap_or(raw);
        let mut fields = line.split(|&b| b == b'\t');
        let (Some(id), Some(name), Some(status), None) =
            (fields.next(), fields.next(), fields.next(), fields.next())
        else {
            return Err(format!(
                "TSV row {row}: expected ID, name and status separated by tabs"
            ));
        };
        let id = std::str::from_utf8(id)
            .ok()
            .filter(|s| {
                (1..=64).contains(&s.len())
                    && s.bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b"#._:/-".contains(&b))
            })
            .ok_or_else(|| {
                format!("TSV row {row}: expected ID of 1-64 ASCII letters, digits or #._:/-")
            })?;
        let text = |bytes, field| {
            std::str::from_utf8(bytes)
                .ok()
                .filter(|s| (1..=4096).contains(&s.len()) && !s.chars().any(char::is_control))
                .ok_or_else(|| {
                    format!(
                        "TSV row {row}: expected {field} of 1-4096 UTF-8 bytes without controls"
                    )
                })
        };
        records.push([id, text(name, "name")?, text(status, "status")?]);
    }
    Ok(records)
}

enum Queue<'a> {
    Sample,
    Records(Vec<Record<'a>>),
}

impl Queue<'_> {
    fn get(&self, index: usize) -> (Cow<'_, str>, &str, &str) {
        match self {
            Self::Records(records) => {
                let [id, name, status] = records[index];
                (Cow::Borrowed(id), name, status)
            }
            Self::Sample => {
                let names = ["Build API", "Test 日本語", "Publish docs", "Sync cache"];
                let states = ["running", "queued", "done"];
                (
                    Cow::Owned(format!("#{:06}", index + 1)),
                    names[index % names.len()],
                    states[index % states.len()],
                )
            }
        }
    }

    fn paint(
        &self,
        ui: &mut Tidal,
        row: Rect,
        id_width: u32,
        index: usize,
        selected: bool,
    ) -> Result<()> {
        let mut theme = Theme::default();
        let active = selected && ui.frame_info().map_or(true, |frame| frame.focused);
        if active {
            theme.bg = theme.selected;
            theme.fg = theme.accent;
            ui.fill(row, ' ', Style::new(theme.fg, theme.bg));
        } else if selected {
            theme.fg = theme.muted;
        }
        let (job_id, title, state) = self.get(index);
        // Give the ID the entire row and use reverse video for selection
        // when even the marker would truncate it.
        if row.w < job_id.len() as u32 + 2 {
            let mut style = Style::new(theme.fg, theme.bg);
            if selected {
                style.attrs = if active {
                    Attrs::REVERSE
                } else {
                    Attrs::UNDERLINE
                };
            }
            let text = if selected && row.w < job_id.len() as u32 {
                match row.w {
                    0..=3 => Cow::Borrowed("↔"),
                    4..=5 => Cow::Borrowed("Grow"),
                    6..=16 => Cow::Borrowed("Resize"),
                    _ => Cow::Owned(format!("Resize to {} cols", job_id.len())),
                }
            } else {
                job_id
            };
            return ui.label_style(row, &text, Align::Left, style);
        }
        let mark = if selected { ">" } else { " " };
        if id_width >= row.w {
            return ui.label(row, &format!("{mark} {job_id}"), Align::Left, theme);
        }
        let status_width = if row.w >= 32 && row.w >= id_width + 20 {
            10
        } else {
            0
        };
        let [mut id, name, status] =
            ui.columns(row, 0, [Fixed(id_width), Flex(1), Fixed(status_width)])?;
        id.w -= 1;
        ui.label(id, &format!("{mark} {job_id}"), Align::Left, theme)?;
        ui.label(name, title, Align::Left, theme)?;
        ui.label(status, state, Align::Right, theme)
    }
}

struct Jobs<'a> {
    queue: Queue<'a>,
    list: VirtualList,
    choice: Option<usize>,
    id_width: u32,
    columns: u32,
}

impl<'a> Jobs<'a> {
    fn new(queue: Queue<'a>) -> Self {
        let (len, id_width) = match &queue {
            Queue::Sample => (MAX_ROWS, 10),
            Queue::Records(records) => {
                let longest = records.iter().map(|row| row[0].len()).max().unwrap_or(0);
                (records.len(), longest as u32 + 3)
            }
        };
        Self {
            queue,
            list: VirtualList::new(len),
            id_width: id_width.max(10),
            columns: 0,
            choice: None,
        }
    }

    fn fits(&self, index: usize) -> bool {
        let cells = match &self.queue {
            Queue::Records(rows) => rows[index][0].len() as u32, // IDs are ASCII.
            Queue::Sample => 7,
        };
        self.columns >= cells
    }
}

impl App for Jobs<'_> {
    fn focused_input(&self) -> bool {
        true
    }

    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key {
                key: Key::Escape,
                mods,
            } if mods == Modifiers::default() => Action::Quit,
            Event::Key {
                key: Key::Enter,
                mods,
            } if mods == Modifiers::default() => {
                // Check the candidate even when Down and Enter arrive together.
                self.choice = self.list.activation_index().filter(|&i| self.fits(i));
                if self.choice.is_some() {
                    Action::Quit
                } else {
                    Action::Ignore
                }
            }
            _ if self.list.handle(event) => Action::Redraw,
            _ => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::default();
        ui.clear(theme.bg);
        self.columns = ui.width();
        let chrome = u32::from(ui.height() >= 3);
        let [mut header, body, footer] =
            ui.rows(ui.area(), 0, [Fixed(chrome), Flex(1), Fixed(chrome)])?;
        let current = self.list.selected().map_or(0, |i| i + 1);
        let title = format!("Job queue   {current} / {}", self.list.len());
        if let (Queue::Records(records), Some(i)) = (&self.queue, self.list.selected()) {
            let id = records[i][0];
            if id.len() > 7 {
                ui.label(header, id, Align::Right, theme)?;
                header.w = header.w.saturating_sub(id.len() as u32 + 1);
            }
        }
        ui.label(
            header,
            &title,
            Align::Left,
            Theme {
                fg: theme.accent,
                ..theme
            },
        )?;
        // Without the header the row must identify the job on its own.
        let id_width = if chrome == 0 {
            self.id_width
        } else {
            self.id_width.min(body.w / 3).max(10)
        };
        self.list.draw(ui, body, |ui, row, index, selected| {
            self.queue.paint(ui, row, id_width, index, selected)
        })?;
        if chrome != 0 {
            let muted = Style::new(theme.muted, theme.bg);
            let enter = if self.fits(current - 1) { "Enter" } else { "" };
            let compact = |key, label, priority| Hint {
                key,
                label,
                priority,
                compact: Some(""),
            };
            ui.hints(
                footer,
                &[
                    compact("↑↓", "Move", 1),
                    Hint::new("PgUp/PgDn", "Page"),
                    Hint::new("Home/End", "Jump"),
                    compact(enter, "Print", 2),
                    compact("Esc", "Quit", 3),
                ],
                HintStyle {
                    gap: 3,
                    alignment: Align::Center,
                    key: muted,
                    label: muted,
                    pressed: None,
                },
            )?;
        }
        Ok(())
    }
}

fn jobs() -> std::result::Result<(), Box<dyn std::error::Error>> {
    let args: Vec<_> = env::args_os().skip(1).collect();
    let (tsv, snapshot) = match args.as_slice() {
        [] => (false, false),
        [arg] if arg == "--help" => {
            writeln!(io::stdout().lock(), "{USAGE}\n  --tsv       Read UTF-8 ID<TAB>NAME<TAB>STATUS rows from redirected stdin (no header)\n  --snapshot  Print an 80 × 12 preview without opening the terminal\nEnter prints the selected ID. Esc cancels.")?;
            return Ok(());
        }
        [arg] if arg == "--snapshot" => (false, true),
        [arg] if arg == "--tsv" => (true, false),
        [a, b] if (a == "--snapshot" && b == "--tsv") || (a == "--tsv" && b == "--snapshot") => {
            (true, true)
        }
        _ => return Err(USAGE.into()),
    };
    let input;
    let queue = if tsv {
        let stdin = io::stdin();
        if stdin.is_terminal() {
            return Err("pipe or redirect TSV input into jobs --tsv".into());
        }
        input = read_tsv(stdin.lock())?;
        Queue::Records(parse_tsv(&input)?)
    } else {
        Queue::Sample
    };
    let mut app = Jobs::new(queue);
    if snapshot {
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        write!(io::stdout().lock(), "{}", screen.snapshot()?)?;
    } else {
        let terminal = TerminalOptions {
            controlling_tty: true,
            ..TerminalOptions::default()
        };
        run_standalone(
            &mut app,
            Options {
                mouse: true,
                terminal,
                ..Options::default()
            },
        )?;
        if let Some(index) = app.choice {
            writeln!(io::stdout().lock(), "{}", app.queue.get(index).0)?;
        }
    }
    Ok(())
}

fn main() {
    if let Err(error) = jobs() {
        eprintln!("jobs: {error}");
        std::process::exit(1);
    }
}

#[cfg(test)]
#[test]
fn choose_from_last_page() -> Result<()> {
    let mut app = Jobs::new(Queue::Sample);
    let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert!(screen.snapshot()?.contains("> #000001 Build API"));
    screen.paste(b"\r\x1b[F");
    assert_eq!(screen.step(Duration::ZERO)?, None);
    screen.resize(1, 1)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.snapshot()?, "↔");
    screen.feed(b"\r");
    assert!(!screen.finished() && screen.app().choice.is_none());
    screen.resize(80, 12)?;
    screen.step(Duration::ZERO)?;
    screen.feed(b"\x1b[6~");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.app().list.selected(), Some(10));
    screen.feed(b"\x1b[F");
    screen.resize(22, 5)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.app().list.visible(), 99_997..100_000);
    let snapshot = screen.snapshot()?;
    assert!(snapshot.contains("Test 日本語"));
    assert!(snapshot.contains("> #100000 Sync cache"));
    assert!(!snapshot.contains("queued"));
    let active = screen.cell_at(0, 3).unwrap().style;
    screen.feed(b"\x1b[O\x1b[H\r");
    screen.step(Duration::ZERO)?;
    assert!(!screen.finished());
    assert_eq!(screen.app().list.visible(), 99_997..100_000);
    assert_eq!(screen.snapshot()?, snapshot);
    assert_eq!(screen.cell_at(0, 3).unwrap().style.bg, Theme::default().bg);
    screen.feed(b"\x1b[I");
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.cell_at(0, 3).unwrap().style, active);
    screen.feed(b"\x1b[<0;1;2M\r");
    assert!(screen.finished());
    assert_eq!(screen.app().choice, Some(99_997));
    Ok(())
}

#[test]
fn tsv_preserves_literal_fields_and_full_ids() -> Result<()> {
    let text = "#1\t  A  \t ok \r\n#1\tB\tready\narch:1/2-long_id.4\t日本語\tdone";
    let records = parse_tsv(text.as_bytes()).unwrap();
    assert_eq!(records[0], ["#1", "  A  ", " ok "]);
    assert_eq!(records[1], ["#1", "B", "ready"]);
    let mut app = Jobs::new(Queue::Records(records));
    let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
    screen.step(Duration::ZERO)?;
    let snapshot = screen.snapshot()?;
    assert!(snapshot.contains("Job queue   1 / 3"));
    assert!(snapshot.contains("> #1      "));
    assert!(snapshot.contains("日本語"));
    screen.feed(b"\x1b[F\r");
    assert!(screen.finished());
    let choice = screen.app().choice.unwrap();
    assert_eq!(screen.app().queue.get(choice).0, "arch:1/2-long_id.4");
    Ok(())
}

#[test]
fn tsv_errors_identify_the_row_and_field_without_echoing_input() {
    for (bad, reason) in [
        (&b"private\tx"[..], "ID, name and status separated by tabs"),
        (
            b"bad id\tx\ty",
            "ID of 1-64 ASCII letters, digits or #._:/-",
        ),
        (
            b"1\tprivate\xff\ty",
            "name of 1-4096 UTF-8 bytes without controls",
        ),
        (
            b"1\tx\tprivate\x1b",
            "status of 1-4096 UTF-8 bytes without controls",
        ),
    ] {
        let input = [b"ok\ta\tb\r\nnext\tc\td\n", bad].concat();
        assert_eq!(
            parse_tsv(&input).unwrap_err(),
            format!("TSV row 3: expected {reason}")
        );
    }
}

#[test]
fn reject_bad_tsv_before_drawing() {
    for invalid in [
        "",
        "\n",
        "id\ta\tb\n\n",
        "id\ta\tb\r",
        "id\ta\tb\r\r\n",
        "id\ta",
        "id\ta\tb\t",
        "\ta\tb",
        "id\t\tb",
        "id\ta\t",
        "bad id\ta\tb",
        "日\ta\tb",
        "id\t\x1b\tb",
        "id\ta\t\x7f",
        "id\t\u{0085}\tb",
        "id\tx\ty\n1\tbad\0\tdata",
    ] {
        assert!(parse_tsv(invalid.as_bytes()).is_err());
    }
}

#[test]
fn tsv_limits_are_inclusive_and_count_bytes() {
    let id = "a".repeat(64);
    let name = "é".repeat(2048);
    assert!(parse_tsv(format!("{id}\t{name}\t{name}").as_bytes()).is_ok());
    assert!(parse_tsv(format!("{id}1\ta\tb").as_bytes()).is_err());
    assert!(parse_tsv(format!("1\t{name}a\tb").as_bytes()).is_err());
    assert!(parse_tsv(format!("1\ta\t{name}b").as_bytes()).is_err());
    let mut rows = "1\ta\tb\n".repeat(MAX_ROWS);
    assert_eq!(parse_tsv(rows.as_bytes()).unwrap().len(), MAX_ROWS);
    rows.push_str("1\ta\tb");
    assert!(parse_tsv(rows.as_bytes()).is_err());
    let large = read_tsv(io::repeat(b'x')).unwrap();
    assert_eq!(large.len(), MAX_BYTES + 1);
    assert!(parse_tsv(&large).is_err());
}
