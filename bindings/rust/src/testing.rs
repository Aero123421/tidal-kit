//! Manual turns for an App, using the native input parser and renderer.
use super::{
    check_size, Action, App, Button, Cell, Error, Event, FrameInfo, ImageProtocol, Key, Mode,
    MouseKind, MousePixelMode, MousePixels, Options, Parser, Result, SvgOptions, Tidal,
};
use std::{ffi::OsString, rc::Rc, time::Duration};

/// Remove one `--snapshot [WIDTH HEIGHT]` option from application arguments.
/// Without dimensions, use `default`. Accept 1..=256 columns and 1..=128 rows.
/// Missing, repeated or malformed options return `None` and leave the arguments intact.
/// Always reject unrecognized arguments before starting an interactive session.
pub fn take_snapshot_size(args: &mut Vec<OsString>, default: (u32, u32)) -> Option<(u32, u32)> {
    let i = args.iter().position(|s| s == "--snapshot")?;
    if args[i + 1..].iter().any(|s| s == "--snapshot") {
        return None;
    }
    let parse = |s: &OsString| {
        let s = s.to_str()?;
        if !s.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        s.parse::<u32>().ok()
    };
    let (size, count) = match &args[i + 1..] {
        [] => (default, 1),
        [flag, ..] if flag.to_str()?.starts_with("--") => (default, 1),
        [w, h, ..] => ((parse(w)?, parse(h)?), 3),
        _ => return None,
    };
    if !(1..=256).contains(&size.0) || !(1..=128).contains(&size.1) {
        return None;
    }
    args.drain(i..i + count);
    Some(size)
}

/// A caller-owned app on a grid (RGB by default). No terminal, environment reads or sleeps.
/// Input calls run event handlers synchronously. Only [Self::step] ticks or draws.
pub struct TestScreen<'a, A: App> {
    physical_height: u32,
    pixels_enabled: bool,
    parser: Parser,
    session: Session<'a, A>,
}

// Test draws have no terminal session to stage the frame or receive requests.
pub(super) type ManualClock = Rc<std::cell::Cell<Option<ManualFrame>>>;

#[derive(Clone, Copy)]
pub(super) struct ManualFrame {
    pub info: FrameInfo,
    pub fps: u32,
}

// Split from the parser so decoded events can be delivered without buffering.
struct Session<'a, A> {
    app: &'a mut A,
    ui: Tidal,
    inline_rows: u32,
    images: ImageProtocol,
    interval: Duration,
    remaining: Duration,
    now: Duration,
    clock: ManualClock,
    next_frame: Option<Duration>,
    redraw_period: Duration,
    redraw_after: Duration,
    reduced_motion: bool,
    focused: bool,
    redraw: bool,
    finished: bool,
    quit_on_ctrl_c: bool,
    focused_input: bool,
    pasting: bool,
    pressed: u8,
}

fn frame_period(fps: u32) -> Option<Duration> {
    let hz = std::num::NonZeroU32::new(fps)?;
    Some(Duration::from_nanos(
        1_000_000_000_u64.div_ceil(hz.get().into()),
    ))
}

impl<A: App> Session<'_, A> {
    fn force_redraw(&mut self) {
        self.redraw = true;
        self.redraw_after = Duration::ZERO;
    }

    fn accept(&mut self, action: Action) {
        match action {
            Action::Ignore => {}
            Action::Redraw => self.redraw = true,
            Action::Quit => self.finished = true,
        }
    }

    // A manually interleaved blur cancels the whole gesture, even if its
    // remaining events arrive after focus returns.
    fn accepts_input(&mut self, event: Event) -> bool {
        if !self.focused {
            return false;
        }
        match event {
            Event::PasteBegin => self.pasting = true,
            Event::PasteByte(_) => return self.pasting,
            Event::PasteEnd => return std::mem::take(&mut self.pasting),
            Event::Mouse {
                button: Button::None,
                kind: kind @ (MouseKind::Release | MouseKind::Move),
                ..
            } => {
                let held = std::mem::take(&mut self.pressed) != 0;
                return kind == MouseKind::Move || held;
            }
            Event::Mouse {
                button: button @ (Button::Left | Button::Middle | Button::Right),
                kind,
                ..
            } => {
                let bit = 1 << button as u32;
                let held = self.pressed & bit != 0;
                match kind {
                    MouseKind::Press => self.pressed |= bit,
                    MouseKind::Move => return held,
                    MouseKind::Release => {
                        self.pressed &= !bit;
                        return held;
                    }
                }
            }
            _ => {}
        }
        true
    }

    fn dispatch(&mut self, event: Event, pixels: Option<MousePixels>) -> Action {
        if self.finished {
            return Action::Quit;
        }
        match event {
            Event::Key {
                key: Key::Character('c'),
                mods,
            } if self.quit_on_ctrl_c && mods.ctrl && !mods.alt && !mods.shift => {
                self.finished = true;
                return Action::Quit;
            }
            Event::Focus(focused) => {
                if self.focused != focused {
                    self.redraw_after = Duration::ZERO;
                }
                self.focused = focused;
                self.redraw = true;
                if focused {
                    self.ui.invalidate();
                } else {
                    self.remaining = Duration::ZERO;
                    self.pasting = false;
                    self.pressed = 0;
                }
            }
            // Outer terminals can report mouse positions without a prompt origin.
            Event::Mouse { .. } if self.inline_rows != 0 => return Action::Ignore,
            _ if self.focused_input && !self.accepts_input(event) => return Action::Ignore,
            _ => {}
        }
        let action = match event {
            Event::Mouse { .. } => self.app.mouse_event(event, pixels),
            _ => self.app.event(event),
        };
        self.accept(action);
        action
    }
}

fn viewport_height(height: u32, inline_rows: u32) -> Result<u32> {
    // Check the physical axis before clipping. Only the allocated viewport
    // counts toward the grid's total cell limit.
    check_size(1, height)?;
    Ok(if inline_rows == 0 {
        height
    } else {
        height.min(inline_rows)
    })
}

impl<'a, A: App> TestScreen<'a, A> {
    /// Supply the physical terminal size and the tick interval used by [crate::run].
    /// Inline mode caps the grid height and disallows mouse reporting. As in
    /// [crate::run], explicit Kitty or Sixel requires full-screen standard I/O.
    /// The harness validates these choices, then draws only cells on every host.
    pub fn new(app: &'a mut A, width: u32, height: u32, options: Options) -> Result<Self> {
        let images = app.image_protocol();
        options.terminal.validate_session(options.mouse, images)?;
        images.validate_sixel_cell(app.sixel_cell())?;
        let mouse = app.mouse_options();
        mouse.flags(options.mouse)?;
        let inline_rows = u32::from(options.terminal.inline_rows);
        let interval = Duration::from_millis(options.tick_ms()?.into());
        let limit = app.max_redraw_fps();
        super::app::validate_redraw_fps(limit)?;
        let mut parser = Parser::new()?;
        if inline_rows > 0 {
            parser.set_inline_input();
        }
        Ok(Self {
            physical_height: height,
            pixels_enabled: mouse.pixels != MousePixelMode::Off,
            session: Session {
                inline_rows,
                quit_on_ctrl_c: app.quit_on_ctrl_c(),
                focused_input: app.focused_input(),
                pasting: false,
                pressed: 0,
                app,
                images,
                ui: Tidal::new(width, viewport_height(height, inline_rows)?)?,
                interval,
                remaining: Duration::ZERO,
                now: Duration::ZERO,
                clock: ManualClock::default(),
                next_frame: None,
                redraw_period: frame_period(limit.into()).unwrap_or_default(),
                redraw_after: Duration::ZERO,
                reduced_motion: false,
                focused: true,
                redraw: true,
                finished: false,
            },
            parser,
        })
    }

    /// Inspect the model between turns.
    pub fn app(&self) -> &A {
        self.session.app
    }

    /// Select an output mode and request a redraw on the next [Self::step].
    /// Use [Mode::Mono] to check the UI without color independently of NO_COLOR.
    pub fn set_mode(&mut self, mode: Mode) -> Result<()> {
        self.session.ui.set_mode(mode)?;
        self.session.force_redraw();
        Ok(())
    }

    /// Choose the motion preference independently of the environment.
    /// Defaults to false. A change requests a draw on the next [Self::step].
    pub fn set_reduced_motion(&mut self, reduced: bool) {
        if self.session.reduced_motion != reduced {
            self.session.reduced_motion = reduced;
            self.session.force_redraw();
        }
    }

    /// Inspect one cell, including its original style. See [Tidal::cell_at].
    pub fn cell_at(&self, x: u32, y: u32) -> Option<Cell> {
        self.session.ui.cell_at(x, y)
    }

    /// Read the requested input position. See [Tidal::text_cursor].
    pub fn text_cursor(&self) -> Option<(u32, u32)> {
        self.session.ui.text_cursor()
    }

    /// Quit and draw/render errors stop all further callbacks.
    pub fn finished(&self) -> bool {
        self.session.finished
    }

    /// Deliver one [App::wake] synchronously, including while unfocused.
    /// No native signal is consumed. Only [Self::step] ticks or draws.
    pub fn wake(&mut self) -> Action {
        let s = &mut self.session;
        if s.finished {
            return Action::Quit;
        }
        let action = s.app.wake();
        s.accept(action);
        action
    }

    /// Send a normalized event. Ctrl+C follows [App::quit_on_ctrl_c].
    /// [App::focused_input] filters events as in a live session, including
    /// drag and paste continuations without a matching start.
    pub fn dispatch(&mut self, event: Event) -> Action {
        // A synthetic focus change can interrupt a report split across feed calls.
        if !self.finished() && matches!(event, Event::Focus(f) if f != self.session.focused) {
            // Older libraries ignore retire_focus, so keep the pointer action.
            self.parser.retire_pointer();
            if self.session.focused_input {
                self.parser.retire_focus();
            }
        }
        self.session.dispatch(event, None)
    }

    /// Deliver a normalized mouse event with optional zero-based pixel data.
    /// A report requires [App::mouse_options] to enable pixels on startup.
    /// Its four values must fit in 16 bits, with positive cell dimensions
    /// and coordinates in the event's cell. Invalid input returns
    /// [Error::InvalidMouseReport] before any callback or state change.
    /// Finished screens always return [Action::Quit].
    pub fn dispatch_mouse(&mut self, event: Event, pixels: Option<MousePixels>) -> Result<Action> {
        if self.finished() {
            return Ok(Action::Quit);
        }
        let Event::Mouse { x, y, .. } = event else {
            return Err(Error::InvalidMouseReport);
        };
        if pixels.is_some_and(|p| !self.pixels_enabled || !p.matches(x, y)) {
            return Err(Error::InvalidMouseReport);
        }
        Ok(self.session.dispatch(event, pixels))
    }

    /// Decode one terminal read. A split paste opener follows its original focus
    /// owner. If that owner changed, the paste and an adjacent Enter in the same
    /// read as its closing delimiter are discarded.
    /// In full-screen mode a discarded left click also drops adjacent plain
    /// Enter keys in that read. Inline screens ignore only the mouse report.
    pub fn feed(&mut self, bytes: &[u8]) {
        if bytes.is_empty() {
            return;
        }
        let session = &mut self.session;
        self.parser.begin_read(&session.ui);
        self.parser.feed(bytes, |event| {
            session.dispatch(event, None);
        });
        // Tab may have moved focus before a partial opener in this same read.
        self.parser.end_read(&session.ui);
    }

    /// Resolve pending input such as a lone Escape without advancing time.
    pub fn timeout(&mut self) {
        let session = &mut self.session;
        self.parser.timeout(|event| {
            session.dispatch(event, None);
        });
    }

    /// Deliver raw data between paste events, bypassing the parser.
    pub fn paste(&mut self, bytes: &[u8]) {
        if self.dispatch(Event::PasteBegin) == Action::Quit {
            return;
        }
        for &byte in bytes {
            if self.dispatch(Event::PasteByte(byte)) == Action::Quit {
                return;
            }
        }
        self.dispatch(Event::PasteEnd);
    }

    /// Resize the physical terminal. A changed viewport clears the grid
    /// and retires a partial mouse press or move from [Self::feed].
    /// A height change beyond the inline cap preserves it but forces a full
    /// repaint because the prompt may have moved.
    pub fn resize(&mut self, width: u32, height: u32) -> Result<()> {
        let s = &mut self.session;
        let rows = viewport_height(height, s.inline_rows)?;
        if (width, rows) != (s.ui.width(), s.ui.height()) {
            s.ui.resize(width, rows)?;
            self.parser.retire_pointer();
            s.force_redraw();
        } else if s.inline_rows != 0 && height != self.physical_height {
            s.ui.invalidate();
            self.parser.retire_pointer();
            s.force_redraw();
        }
        self.physical_height = height;
        Ok(())
    }

    /// Advance by elapsed time. Run at most one tick, then at most one draw.
    /// The frame clock starts at zero and advances even while unfocused.
    /// A due [Tidal::request_frame] causes a draw independently of ticks.
    /// [App::max_redraw_fps] delays pending draws until the interval has
    /// elapsed, rounded up to nanoseconds. Handlers and ticks keep running.
    /// None means idle, waiting for that deadline, or finished. Some(0)
    /// means a draw with an empty diff.
    /// Counts come from [Tidal::render] on the visible grid. Terminal-specific
    /// inline cursor positioning and cleanup are outside the harness.
    pub fn step(&mut self, elapsed: Duration) -> Result<Option<usize>> {
        Ok(self.step_bytes(elapsed)?.map(<[u8]>::len))
    }

    /// Advance one turn like [Self::step], borrowing the ANSI diff instead of
    /// counting its bytes. A second call advances another turn. Copy the bytes
    /// if needed beyond the next input, resize or step.
    pub fn step_bytes(&mut self, elapsed: Duration) -> Result<Option<&[u8]>> {
        let s = &mut self.session;
        if s.finished {
            return Ok(None);
        }
        s.now = s.now.saturating_add(elapsed);
        if s.next_frame.is_some_and(|when| s.now >= when) {
            s.redraw = true;
        }
        if s.focused && !s.interval.is_zero() {
            s.remaining = s.remaining.saturating_sub(elapsed);
            if s.remaining.is_zero() {
                s.remaining = s.interval;
                let action = s.app.tick();
                s.accept(action);
            }
        }
        // Keep the dirty bit until a draw actually runs. New requests
        // cannot move the deadline, and a late turn starts a fresh interval.
        if s.finished || !s.redraw || s.now < s.redraw_after {
            return Ok(None);
        }
        s.redraw = false;
        s.redraw_after = s.now.saturating_add(s.redraw_period);
        // A callback may swap out its Tidal. Detach any retained clock
        // before staging another frame, reusing the allocation normally.
        Rc::make_mut(&mut s.clock).set(Some(ManualFrame {
            info: FrameInfo {
                seconds: s.now.as_secs_f64(),
                focused: s.focused,
                reduced_motion: s.reduced_motion,
            },
            fps: 0,
        }));
        s.ui.manual_clock = Some(s.clock.clone());
        let draw = s
            .images
            .validate_sixel_cell(s.app.sixel_cell())
            .and_then(|()| s.app.draw(&mut s.ui));
        let presented =
            s.ui.manual_clock
                .take()
                .is_some_and(|clock| Rc::ptr_eq(&clock, &s.clock));
        // Any draw supersedes the previous request. Late turns never catch up.
        s.next_frame = s
            .clock
            .take()
            .filter(|_| presented)
            .and_then(|frame| s.now.checked_add(frame_period(frame.fps)?));
        let result = match draw {
            Ok(()) => s.ui.render(),
            Err(error) => Err(error),
        };
        s.finished = result.is_err();
        result.map(Some)
    }

    /// Plain text of the current grid, including trailing spaces.
    pub fn snapshot(&self) -> Result<String> {
        self.session.ui.snapshot()
    }

    /// Export the current grid as in [Tidal::snapshot_svg]. Call [Self::step]
    /// first to include a pending redraw.
    pub fn snapshot_svg(&self, options: SvgOptions) -> Result<String> {
        self.session.ui.snapshot_svg(options)
    }
}
