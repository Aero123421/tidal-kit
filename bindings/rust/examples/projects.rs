//! Filter projects, preview Markdown and review a choice in a modal dialog.
use std::{
    env,
    io::{self, IsTerminal, Write},
};
use tidal_kit::{
    run_standalone, Action, Align, App, Bar, BarOptions, ButtonState, Event, FocusRegion,
    FocusRouter, Key, Options, PickResult, Picker, Rect, Result, TerminalOptions, Theme, Tidal,
    Track::*,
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

const SEARCH: u32 = 1;
const REVIEW: u32 = 2;
const PRINT: u32 = 3;
const CANCEL: u32 = 4;

struct Projects {
    picker: Picker,
    focus: FocusRouter,
    reviewing: Option<usize>,
    modal_visible: bool,
    rejected: bool,
    pasting: bool,
    choice: Option<usize>,
}

impl Projects {
    fn new() -> Result<Self> {
        Ok(Self {
            picker: Picker::new(&LABELS)?,
            focus: FocusRouter::new(2)?,
            reviewing: None,
            modal_visible: false,
            rejected: false,
            pasting: false,
            choice: None,
        })
    }

    fn button_state(&self, id: u32, active: bool) -> ButtonState {
        if active {
            self.focus.button_state(id)
        } else {
            ButtonState::Normal
        }
    }

    fn dialog(&mut self, ui: &mut Tidal, index: usize, active: bool) -> Result<()> {
        let theme = Theme::DUSK;
        if ui.width() < 16 || ui.height() < 4 {
            // An empty modal still blocks clicks and typing behind the dialog.
            self.focus.sync(ui, &[], true)?;
            ui.clear(theme.bg);
            return ui.label(ui.area(), "Esc Cancel", Align::Center, theme);
        }
        let (w, h) = (ui.width().min(40), ui.height().min(6));
        let area = Rect::new((ui.width() - w) / 2, (ui.height() - h) / 2, w, h);
        let inner = ui.titled_panel(area, "Review project", theme)?;
        let [name, actions] = ui.rows(inner, 0, [Flex(1), Fixed(1)])?;
        let [print, cancel] = ui.columns(actions, 1, [Flex(1), Flex(1)])?;
        self.focus.sync(
            ui,
            &[
                FocusRegion::new(PRINT, print).capture().modal(),
                FocusRegion::new(CANCEL, cancel).capture().modal(),
            ],
            true,
        )?;
        ui.label(name, LABELS[index], Align::Center, theme)?;
        ui.button_state(print, "Print", self.button_state(PRINT, active), theme)?;
        ui.button_state(cancel, "Cancel", self.button_state(CANCEL, active), theme)
    }
}

impl App for Projects {
    fn focused_input(&self) -> bool {
        true
    }

    fn event(&mut self, event: Event) -> Action {
        let held = self.focus.pressed();
        let Some(route) = self.focus.route(event) else {
            return Action::Ignore;
        };
        // Invalidation stops control dispatch. Gate our own Esc shortcut too.
        if self.reviewing.is_some() != self.modal_visible {
            return Action::Redraw;
        }
        let confirmed = self.focus.confirmed();
        let redraw = route.consumed || held != self.focus.pressed();
        if self.pasting && (route.focused != Some(SEARCH) || event == Event::Focus(false)) {
            // The router drops the paste tail. Discard the prefix in the editor.
            self.picker.handle(Event::Focus(false));
            self.picker.handle(Event::PasteEnd);
            self.pasting = false;
            self.rejected = true;
            return Action::Redraw;
        }
        let escape = matches!(
            event,
            Event::Key {
                key: Key::Escape,
                ..
            }
        );
        if let Some(index) = self.reviewing {
            if confirmed == Some(PRINT) {
                self.choice = Some(index);
                return Action::Quit;
            }
            if confirmed == Some(CANCEL) || escape {
                self.reviewing = None;
                self.focus.invalidate();
                return Action::Redraw;
            }
        } else if escape {
            return Action::Quit;
        } else if route.target == Some(SEARCH) || confirmed == Some(REVIEW) {
            // A rejected paste can leave a preview visible. Ask the picker
            // to validate the selection through both activation paths.
            let review = route.target == Some(REVIEW);
            let input = if review {
                Event::Key {
                    key: Key::Enter,
                    mods: Default::default(),
                }
            } else {
                event
            };
            match input {
                Event::PasteBegin => self.pasting = true,
                Event::PasteEnd => self.pasting = false,
                _ => {}
            }
            match self.picker.handle(input) {
                PickResult::Chosen(i) if review => {
                    self.reviewing = Some(i);
                    self.focus.invalidate();
                }
                PickResult::Chosen(i) => {
                    self.choice = Some(i);
                    return Action::Quit;
                }
                PickResult::Cancelled => return Action::Quit,
                PickResult::Changed => self.rejected = false,
                PickResult::Rejected => self.rejected = true,
                _ if !redraw => return Action::Ignore,
                _ => {}
            }
            return Action::Redraw;
        }
        if redraw {
            Action::Redraw
        } else {
            Action::Ignore
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let theme = Theme::DUSK;
        ui.clear(theme.bg);
        self.modal_visible = self.reviewing.is_some();
        let compact = ui.width() < 24 || ui.height() < 10;
        let (list, review, footer) = if compact {
            (ui.area(), Rect::default(), None)
        } else {
            let [body, footer] = ui.rows(ui.area(), 0, [Flex(1), Fixed(1)])?;
            let tracks = [Flex(2), Flex(3)];
            let [mut left, right] = if ui.width() < 60 {
                ui.rows(body, 1, tracks)?
            } else {
                ui.columns(body, 1, tracks)?
            };
            let review = if left.h >= 5 {
                left.h -= 1;
                Rect::new(left.x + 1, left.y + left.h, left.w - 2, 1)
            } else {
                Rect::default()
            };
            let list = ui.titled_panel(left, "Projects", theme)?;
            let mut detail = ui.titled_panel(right, "Details", theme)?;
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
            (list, review, Some(footer))
        };
        // A missing or rejected selection disables Review. If only space is
        // missing, keep the empty region enabled so focus can resume there.
        let enabled = self.picker.selected().is_some() && !self.rejected;
        if !self.modal_visible {
            let button = FocusRegion::new(REVIEW, review).capture();
            self.focus.sync(
                ui,
                &[
                    FocusRegion::new(SEARCH, list),
                    if enabled { button } else { button.disabled() },
                ],
                false,
            )?;
        }
        // Preserve the router's keyboard target while the window is inactive.
        let active = ui.frame_info().map_or(true, |frame| frame.focused);
        let focused = self.focus.current().filter(|_| !self.modal_visible);
        self.picker
            .draw(ui, list, active && focused == Some(SEARCH), theme)?;
        if enabled && review.w > 0 {
            let state = if self.modal_visible {
                ButtonState::Disabled
            } else {
                self.button_state(REVIEW, active)
            };
            ui.button_state(review, "Review", state, theme)?;
        }
        if let Some(footer) = footer {
            let keys = match footer.w {
                _ if self.modal_visible => "Tab Swap   Esc Cancel",
                _ if focused.is_none() => "Tab Filter  Esc Quit",
                _ if focused == Some(REVIEW) => "Enter Review  Tab Back",
                0..=33 => "Enter Print  Esc Quit",
                34..=50 => "↑↓ Select   Enter Print   Esc Quit",
                51..=62 => "Type to filter   ↑↓ Select   Enter Print   Esc Quit",
                _ => "Type to filter   ↑↓ Select   Enter Print   Esc Quit   Tab Focus",
            };
            ui.label(footer, keys, Align::Center, theme)?;
        }
        if let Some(index) = self.reviewing {
            self.dialog(ui, index, active)?;
        }
        Ok(())
    }
}

fn main() -> std::result::Result<(), Box<dyn std::error::Error>> {
    const USAGE: &str = "usage: projects [--snapshot [WIDTH HEIGHT]]";
    let mut args: Vec<_> = env::args_os().skip(1).collect();
    let snapshot = tidal_kit::take_snapshot_size(&mut args, (80, 12));
    match (args.as_slice(), snapshot) {
        ([], None) => {
            let mut app = Projects::new()?;
            run_standalone(
                &mut app,
                Options {
                    mouse: true,
                    terminal: TerminalOptions {
                        controlling_tty: !io::stdin().is_terminal() || !io::stdout().is_terminal(),
                        ..TerminalOptions::default()
                    },
                    ..Options::default()
                },
            )?;
            if let Some(index) = app.choice {
                writeln!(io::stdout().lock(), "{}", LABELS[index])?;
            }
        }
        ([], Some((width, height))) => {
            let mut ui = Tidal::new(width, height)?;
            // A text snapshot has no background color for partial downward bars.
            ui.set_mode(tidal_kit::Mode::Mono)?;
            Projects::new()?.draw(&mut ui)?;
            let mut out = io::stdout().lock();
            write!(out, "{}", ui.snapshot()?)?;
            out.flush()?;
        }
        ([arg], None) if arg == "--help" || arg == "-h" => {
            writeln!(
                io::stdout().lock(),
                "{USAGE}\nType to filter. Use the arrows to select. Enter prints the label. Esc quits.\n\
                 --snapshot  Print a preview without opening a terminal (default 80 x 12, max 256 x 128)."
            )?;
        }
        _ => {
            eprintln!("{USAGE}");
            std::process::exit(1);
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Duration;
    use tidal_kit::{Attrs, Button, MouseKind, TestScreen};

    #[test]
    fn filter_preview_and_choose() -> Result<()> {
        let mut app = Projects::new()?;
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

    fn pointer(kind: MouseKind, area: Rect) -> Event {
        Event::Mouse {
            button: Button::Left,
            kind,
            x: area.x,
            y: area.y,
            mods: Default::default(),
        }
    }

    #[test]
    fn blur_preserves_search_and_modal_but_drops_the_press() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"release");
        screen.step(Duration::ZERO)?;
        let cursor = screen.text_cursor().unwrap();
        screen.feed(b"\x1b[Ostray\r");
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.text_cursor(), None);
        assert_eq!(screen.app().focus.current(), Some(SEARCH));
        assert_eq!(screen.app().picker.selected(), Some(2));
        screen.feed(b"\x1b[I");
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.text_cursor(), Some(cursor));
        screen.feed(b"\t\r");
        screen.step(Duration::ZERO)?;
        let print = screen.app().focus.bounds(PRINT).unwrap();
        screen.dispatch(pointer(MouseKind::Press, print));
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.pressed(), Some(PRINT));
        screen.feed(b"\x1b[O\t\r");
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.pressed(), None);
        assert_eq!(screen.app().focus.current(), Some(PRINT));
        let attrs = screen.cell_at(print.x, print.y).unwrap().style.attrs;
        assert!(!attrs.contains(Attrs::REVERSE) && !attrs.contains(Attrs::UNDERLINE));
        screen.feed(b"\x1b[I");
        screen.dispatch(pointer(MouseKind::Release, print));
        screen.step(Duration::ZERO)?;
        assert!(!screen.finished() && screen.app().reviewing == Some(2));
        let attrs = screen.cell_at(print.x, print.y).unwrap().style.attrs;
        assert!(attrs.contains(Attrs::REVERSE) && !attrs.contains(Attrs::UNDERLINE));
        screen.feed(b"\t\r");
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.current(), Some(REVIEW));
        Ok(())
    }

    #[test]
    fn review_traps_input_and_restores_focus() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        let review = screen.app().focus.bounds(REVIEW).unwrap();
        screen.feed(b"release\t\r\r"); // Repeated Enter cannot confirm an unseen dialog.
        screen.step(Duration::ZERO)?;
        assert!(screen.snapshot()?.contains("Review project"));
        assert_eq!(screen.app().focus.current(), Some(PRINT));
        screen.dispatch(pointer(MouseKind::Press, review)); // Block a click behind the modal.
        screen.resize(52, 18)?; // The picker moves above the preview.
        screen.step(Duration::ZERO)?;
        screen.feed(b"ignored\t\r"); // Cancel
        screen.step(Duration::ZERO)?;
        assert!(!screen.finished());
        assert_eq!(screen.app().focus.current(), Some(REVIEW));
        assert!(screen.snapshot()?.contains("Enter Review"));
        let resized = screen.app().focus.bounds(REVIEW).unwrap();
        assert_ne!(resized, review);
        screen.dispatch(pointer(MouseKind::Press, resized));
        screen.step(Duration::ZERO)?;
        assert!(screen
            .cell_at(resized.x, resized.y)
            .unwrap()
            .style
            .attrs
            .contains(Attrs::UNDERLINE));
        screen.dispatch(pointer(MouseKind::Release, resized));
        screen.step(Duration::ZERO)?;
        let print = screen.app().focus.bounds(PRINT).unwrap();
        screen.dispatch(pointer(MouseKind::Press, print));
        screen.step(Duration::ZERO)?;
        assert!(screen
            .cell_at(print.x, print.y)
            .unwrap()
            .style
            .attrs
            .contains(Attrs::UNDERLINE));
        assert_eq!(screen.app().choice, None);
        screen.dispatch(pointer(MouseKind::Release, print));
        assert_eq!(screen.app().choice, Some(2));
        Ok(())
    }

    #[test]
    fn release_over_cancel_or_after_resize_does_not_print() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\t ");
        screen.step(Duration::ZERO)?;
        let print = screen.app().focus.bounds(PRINT).unwrap();
        let cancel = screen.app().focus.bounds(CANCEL).unwrap();
        screen.dispatch(pointer(MouseKind::Press, print));
        screen.dispatch(pointer(MouseKind::Move, cancel));
        screen.step(Duration::ZERO)?;
        assert!(!screen
            .cell_at(print.x, print.y)
            .unwrap()
            .style
            .attrs
            .contains(Attrs::UNDERLINE));
        screen.dispatch(pointer(MouseKind::Release, cancel));
        assert!(screen.app().reviewing.is_some());
        screen.dispatch(pointer(MouseKind::Press, print));
        screen.resize(52, 18)?;
        screen.step(Duration::ZERO)?;
        let moved = screen.app().focus.bounds(PRINT).unwrap();
        assert_ne!(print, moved);
        screen.dispatch(pointer(MouseKind::Release, moved));
        assert!(!screen.finished());
        assert_eq!(screen.app().choice, None);
        Ok(())
    }

    #[test]
    fn compact_picker_waits_for_tab_when_review_loses_space() -> Result<()> {
        for (width, height) in [(40, 1), (24, 10)] {
            let mut app = Projects::new()?;
            let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
            screen.step(Duration::ZERO)?;
            screen.feed(b"release\t");
            screen.step(Duration::ZERO)?;
            assert_eq!(screen.app().focus.current(), Some(REVIEW));
            screen.resize(width, height)?;
            screen.step(Duration::ZERO)?;
            assert_eq!(screen.app().focus.current(), None);
            let suspended = screen.snapshot()?;
            assert!(!suspended.contains("Enter Print"));
            if height > 1 {
                assert!(suspended.contains("Tab Filter"));
            }
            screen.feed(b"\r \r");
            screen.step(Duration::ZERO)?;
            assert!(!screen.finished());
            assert_eq!(screen.app().choice, None);
            assert_eq!(screen.app().focus.current(), None);

            screen.feed(b"\t");
            screen.step(Duration::ZERO)?;
            assert_eq!(screen.app().focus.current(), Some(SEARCH));
            assert_eq!(screen.app().focus.bounds(SEARCH).unwrap().h, 1);
            let snapshot = screen.snapshot()?;
            assert!(snapshot.contains("> Release"));
            if height > 1 {
                assert!(snapshot.contains("Enter Print"));
            }
            screen.feed(b"\r");
            assert_eq!(screen.app().choice, Some(2));
        }
        Ok(())
    }

    #[test]
    fn review_resumes_after_resize_without_turning_enter_into_print() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\t");
        screen.step(Duration::ZERO)?;
        screen.resize(24, 10)?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\r");
        screen.resize(80, 12)?;
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.current(), Some(REVIEW));
        assert!(screen.snapshot()?.contains("Enter Review"));
        screen.feed(b"\r");
        assert_eq!(screen.app().reviewing, Some(0));
        assert!(!screen.finished());
        Ok(())
    }

    #[test]
    fn compact_picker_keeps_an_already_focused_search() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"release");
        screen.resize(24, 10)?;
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.current(), Some(SEARCH));
        assert!(screen.snapshot()?.contains("Enter Print"));
        screen.feed(b"\r");
        assert_eq!(screen.app().choice, Some(2));
        Ok(())
    }

    #[test]
    fn compact_picker_waits_for_the_current_label() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 5, 1, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\r");
        assert!(!screen.finished());
        screen.resize(40, 1)?;
        screen.step(Duration::ZERO)?;
        assert!(screen.snapshot()?.contains(LABELS[0]));
        screen.feed(b"\x1b[B\r"); // Down changes the preview before a repaint.
        assert!(!screen.finished());
        screen.resize(1, 2)?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\r"); // One cell cannot show the selected wide glyph.
        assert!(!screen.finished());
        screen.resize(40, 1)?;
        screen.step(Duration::ZERO)?;
        assert!(screen.snapshot()?.contains(LABELS[1]));
        screen.feed(b"\r");
        assert_eq!(screen.app().choice, Some(1));
        Ok(())
    }

    #[test]
    fn compact_modal_does_not_change_cancel_into_print() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\t\r");
        screen.step(Duration::ZERO)?;
        let print = screen.app().focus.bounds(PRINT).unwrap();
        screen.feed(b"\t");
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.current(), Some(CANCEL));
        for (width, height) in [(14, 3), (1, 1), (80, 3)] {
            screen.resize(width, height)?;
            screen.step(Duration::ZERO)?;
            assert_eq!(screen.app().focus.current(), None);
            screen.dispatch(pointer(MouseKind::Press, print));
            screen.feed(b" \r\t");
            screen.step(Duration::ZERO)?;
            assert!(!screen.finished());
            assert!(screen.app().reviewing.is_some());
        }
        screen.resize(80, 12)?;
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.current(), Some(CANCEL));
        screen.feed(b"\r");
        screen.step(Duration::ZERO)?;
        assert_eq!(screen.app().focus.current(), Some(REVIEW));
        assert!(!screen.finished());
        assert_eq!(screen.app().choice, None);
        Ok(())
    }

    #[test]
    fn compact_modal_blocks_input_until_escape() -> Result<()> {
        let mut app = Projects::new()?;
        let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
        screen.step(Duration::ZERO)?;
        screen.feed(b"\t ");
        screen.step(Duration::ZERO)?;
        screen.resize(14, 3)?;
        screen.step(Duration::ZERO)?;
        assert!(screen.snapshot()?.contains("Esc Cancel"));
        screen.feed(b"\r\x1b");
        screen.timeout();
        screen.step(Duration::ZERO)?;
        assert!(!screen.finished());
        assert_eq!(screen.app().focus.current(), None);
        screen.feed(b"\r");
        assert!(!screen.finished());
        screen.feed(b"\t");
        assert_eq!(screen.app().focus.current(), Some(SEARCH));
        Ok(())
    }

    #[test]
    fn rejected_and_interrupted_pastes_do_not_confirm_stale_choices() -> Result<()> {
        for interrupt in [None, Some(&b"\t"[..]), Some(&b"\x1b[O\x1b[I"[..])] {
            let mut app = Projects::new()?;
            let mut screen = TestScreen::new(&mut app, 80, 12, Options::default())?;
            screen.step(Duration::ZERO)?;
            if let Some(keys) = interrupt {
                screen.dispatch(Event::PasteBegin);
                screen.dispatch(Event::PasteByte(b'x'));
                screen.feed(keys);
                screen.dispatch(Event::PasteEnd);
                assert!(!screen.app().pasting);
            } else {
                screen.paste(b"release\n");
                screen.feed(b"\t");
            }
            screen.feed(b"\r");
            screen.step(Duration::ZERO)?;
            assert!(!screen.finished());
            assert!(screen.app().reviewing.is_none());
            assert_eq!(screen.app().focus.current(), Some(SEARCH));
            assert!(screen.app().focus.bounds(REVIEW).is_none());
            screen.feed(b"build\r");
            assert_eq!(screen.app().choice, Some(0));
        }
        Ok(())
    }
}
