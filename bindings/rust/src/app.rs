//! Event-driven terminal applications.
use super::{ffi, Error, Event, Mode, MousePixels, Result, SessionOptions, SessionStep, Tidal};
use std::{ffi::c_void, ptr::NonNull, sync::Arc, time::Duration};

/// What the runtime should do after an event, tick or wake.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Action {
    Ignore,
    Redraw,
    Quit,
}

#[derive(Debug, Default, Clone, Copy)]
pub struct TerminalOptions {
    /// Leave stdin and stdout to the caller. Requires a foreground
    /// `/dev/tty` on Linux or macOS, or an attached console on Windows.
    pub controlling_tty: bool,
    /// Reserve up to this many rows, starting on a blank line. Zero uses
    /// the alternate screen. Interactive inline mode requires Linux or
    /// macOS and does not support mouse reporting.
    pub inline_rows: u16,
}

impl TerminalOptions {
    pub(super) fn flags(self, standalone: bool) -> u32 {
        const TIDAL_STANDALONE: u32 = 0x20;
        u32::from(self.controlling_tty) | if standalone { TIDAL_STANDALONE } else { 0 }
    }

    // Headless tests enforce the same option combinations on every host.
    pub(crate) fn validate_session(self, mouse: bool, images: ImageProtocol) -> Result<()> {
        if self.inline_rows > 8192
            || (self.inline_rows != 0 && mouse)
            || (matches!(images, ImageProtocol::Kitty | ImageProtocol::Sixel)
                && (self.inline_rows != 0 || self.controlling_tty))
        {
            return Err(Error::InvalidTerminalOptions);
        }
        Ok(())
    }

    pub(super) fn validate(self, mouse: bool, images: ImageProtocol) -> Result<()> {
        self.validate_session(mouse, images)?;
        let posix_tty = cfg!(any(target_os = "linux", target_os = "macos"));
        if (self.inline_rows != 0 && !posix_tty)
            || (self.controlling_tty && !posix_tty && !cfg!(windows))
        {
            return Err(Error::InvalidTerminalOptions);
        }
        Ok(())
    }
}

#[derive(Debug, Default, Clone, Copy)]
pub struct Options {
    pub terminal: TerminalOptions,
    /// Request mouse events, including drags and scrolling. See [App::mouse_options].
    pub mouse: bool,
    /// Zero disables ticks. Other durations round up to whole milliseconds.
    pub tick_interval: Duration,
}

impl Options {
    pub(crate) fn tick_ms(self) -> Result<u32> {
        duration_ms(self.tick_interval)
    }
}

pub(super) fn duration_ms(duration: Duration) -> Result<u32> {
    u32::try_from(duration.as_nanos().div_ceil(1_000_000)).map_err(|_| Error::InvalidInterval)
}

pub(super) fn validate_redraw_fps(fps: u16) -> Result<()> {
    if fps > 240 {
        return Err(Error::InvalidTerminalOptions);
    }
    Ok(())
}

/// How [run] and [run_with_waker] present images drawn with [Tidal::draw_rgb].
/// This is available in the core library, including without the `pixels` feature.
#[repr(u32)]
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum ImageProtocol {
    /// Portable cell rendering, the default for existing applications.
    #[default]
    Cells = 0,
    /// Use Kitty Graphics on recognized local terminals, otherwise use cells.
    /// Inline prompts, controlling TTYs, SSH and multiplexers use cells.
    /// Never selects Sixel.
    Auto = 1,
    /// Request Kitty Graphics explicitly. Only use on known compatible
    /// terminals. Inline and controlling TTY sessions reject this option.
    Kitty = 2,
    /// Request Sixel on full-screen standard I/O. Use only with private color
    /// registers, cursor-relative graphics and text erasure. Inline and
    /// controlling TTY sessions reject this option. Requires exact cell sizes
    /// measured on Linux or macOS or supplied by [App::sixel_cell]. Leave at
    /// least six pixels below the pane. Panes beyond 4,096 pixels per axis or
    /// 1,048,576 total and monochrome sessions use cells.
    Sixel = 3,
}

impl ImageProtocol {
    pub(crate) fn validate_sixel_cell(self, cell: Option<(u16, u16)>) -> Result<()> {
        match cell {
            None => Ok(()),
            Some((1..=256, 1..=256)) if self == Self::Sixel => Ok(()),
            _ => Err(Error::InvalidTerminalOptions),
        }
    }
}

/// How to request subcell input on Linux and macOS. All modes retain cell
/// events when negotiation fails or an exact cell size is unavailable.
/// Windows always reports cells. Independent of [ImageProtocol].
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub enum MousePixelMode {
    /// Ordinary cell reports.
    #[default]
    Off,
    /// Probe recognized local Kitty sessions on standard I/O.
    Auto,
    /// Probe a known terminal that counts pixels from (0, 0).
    ZeroBased,
    /// Probe a known terminal that counts pixels from (1, 1).
    OneBased,
}

/// Additional reports for mouse-enabled apps. See [App::mouse_options].
#[derive(Debug, Default, Clone, Copy, PartialEq, Eq)]
pub struct MouseOptions {
    /// Request unpressed motion ([crate::MouseKind::Move] with [crate::Button::None]).
    pub hover: bool,
    pub pixels: MousePixelMode,
}

impl MouseOptions {
    pub(crate) fn flags(self, mouse: bool) -> Result<u32> {
        let flags = if self.hover { 0x100 } else { 0 }
            | match self.pixels {
                MousePixelMode::Off => 0,
                MousePixelMode::Auto => 0x200,
                MousePixelMode::ZeroBased => 0x400,
                MousePixelMode::OneBased => 0x800,
            };
        if !mouse && flags != 0 {
            return Err(Error::InvalidTerminalOptions);
        }
        Ok(flags)
    }
}

/// All methods run on the calling thread. Keep callbacks short.
pub trait App {
    /// Read once at startup. By default Ctrl+C quits before [Self::event].
    /// Return false to handle it as a key and provide another way to quit.
    /// Bracketed paste and process signals are unaffected.
    fn quit_on_ctrl_c(&self) -> bool {
        true
    }

    /// Return true to suppress input between terminal focus loss and regain.
    /// Read once at startup. Focus reports, wakes and the default Ctrl+C exit
    /// still work. Cancel pending gestures on focus loss. Terminals without
    /// focus reports cannot gate input.
    fn focused_input(&self) -> bool {
        false
    }

    /// Limit ordinary redraws to 1..=240 per second. Zero (the default)
    /// leaves redraws uncapped. Read once at startup. Higher values return
    /// [Error::InvalidTerminalOptions] before opening a terminal.
    ///
    /// Input, ticks and wakes still run. Multiple [Action::Redraw] requests
    /// share the next draw, even if input stops. This also limits animation
    /// draws from [Tidal::request_frame] but never schedules a frame by itself.
    /// The first draw, resize and focus changes bypass the limit and restart
    /// its interval. A nonzero limit requires a matching native library.
    fn max_redraw_fps(&self) -> u16 {
        0
    }

    /// Choose extra mouse reports once at startup. If either option is
    /// enabled, set [Options::mouse] to true and use a full-screen session.
    fn mouse_options(&self) -> MouseOptions {
        MouseOptions::default()
    }

    /// Receives every [Event::Mouse] instead of [Self::event]. The default
    /// forwards it there unchanged. Use [Event::mouse_position] for fractional
    /// cells, or keep using the integer cell coordinates for ordinary widgets.
    /// `pixels` is absent on cell reports and outside releases. For synthetic
    /// pixel input, see [crate::TestScreen::dispatch_mouse].
    fn mouse_event(&mut self, event: Event, _pixels: Option<MousePixels>) -> Action {
        self.event(event)
    }

    /// Choose the image protocol once at startup. The default is
    /// [ImageProtocol::Cells]. Return [ImageProtocol::Auto] to opt in.
    ///
    /// Draw each image again on every frame. The runtime handles presentation
    /// and removes retired images. Up to eight panes can use pixels.
    /// Partly covered Kitty or Sixel panes can keep pixels in up to 16 visible rectangles
    /// if each cell spans whole pixels on both axes of the transferred bitmap.
    /// Other partial overlaps, low memory or monochrome rendering can cause
    /// a pane to use cells. [crate::TestScreen] always draws cells.
    fn image_protocol(&self) -> ImageProtocol {
        ImageProtocol::Cells
    }

    /// Override Sixel cell measurements with exact (width, height) in pixels.
    /// Only valid with [ImageProtocol::Sixel], with each axis in 1..=256.
    /// Read at startup and before each draw. Update after a font change and
    /// request a redraw. Use only with a known compatible terminal, including
    /// on Windows. The default uses measured dimensions or falls back to cells.
    fn sixel_cell(&self) -> Option<(u16, u16)> {
        None
    }

    /// Paint the entire surface at its current size. The runtime presents it.
    /// Use [Tidal::frame_info] and [Tidal::request_frame] for motion without ticks.
    fn draw(&mut self, ui: &mut Tidal) -> Result<()>;
    fn event(&mut self, event: Event) -> Action;
    /// Called before the first frame, then at most once per interval while focused.
    fn tick(&mut self) -> Action {
        Action::Ignore
    }
    /// Called by [run_with_waker] or [run_standalone_with_waker] after notifications, even
    /// while unfocused. Read pending data without blocking the UI thread.
    fn wake(&mut self) -> Action {
        Action::Ignore
    }
}

/// A cloneable signal for waking an idle [App] from any thread.
///
/// Send data through a channel first, then call [Self::notify]. A notification
/// carries no payload. Several calls can result in just one [App::wake].
/// The final handle releases the native resources.
#[derive(Clone)]
pub struct Waker(Arc<NativeWaker>);

struct NativeWaker {
    ptr: NonNull<c_void>,
}

// SAFETY: the native waker supports concurrent notification from any thread
// and destruction on any thread after the last use. The only receiving API
// requires a native terminal session, which is exclusive across the process.
unsafe impl Send for NativeWaker {}
unsafe impl Sync for NativeWaker {}

impl Drop for NativeWaker {
    fn drop(&mut self) {
        // SAFETY: the last Arc owns the handle and no calls can still borrow it.
        unsafe { ffi::tidal_waker_destroy(self.ptr.as_ptr()) }
    }
}

impl Waker {
    pub(super) fn as_ptr(&self) -> *mut c_void {
        self.0.ptr.as_ptr()
    }

    /// Allocate the signal without opening a terminal. Returns [Error::Waker]
    /// if native resources are unavailable.
    pub fn new() -> Result<Self> {
        super::check_abi()?;
        // SAFETY: a successful call returns a fresh, exclusively owned handle.
        let ptr = NonNull::new(unsafe { ffi::tidal_waker_create() }).ok_or(Error::Waker)?;
        Ok(Self(Arc::new(NativeWaker { ptr })))
    }

    /// Request a wake without waiting for the UI. Success includes coalescing
    /// with a pending wake and does not imply a running receiver. A native
    /// notification failure returns [Error::Waker].
    pub fn notify(&self) -> Result<()> {
        // SAFETY: self keeps the thread-safe signal alive through this call.
        if unsafe { ffi::tidal_waker_notify(self.0.ptr.as_ptr()) } == 1 {
            Ok(())
        } else {
            Err(Error::Waker)
        }
    }
}

/// Own the interactive terminal until Quit, EOF or an error. Ctrl+C quits
/// by default. See [App::quit_on_ctrl_c]. Restoration also runs on unwind.
/// No signal handlers are installed. For a foreground CLI that owns its
/// signals, use [run_standalone].
/// Use a matching native library from Tidal Kit 2.0.0 or later in the 2.x line.
pub fn run(app: &mut impl App, options: Options) -> Result<()> {
    drive(app, options, None, false)
}

/// Run with the same terminal ownership and cleanup as [run], delivering
/// notifications through [App::wake]. No tick interval is required. Only
/// one session may run at a time, even when different wakers are supplied.
pub fn run_with_waker(app: &mut impl App, options: Options, waker: &Waker) -> Result<()> {
    drive(app, options, Some(waker), false)
}

/// Like [run], for a foreground executable that owns process signal handling.
///
/// On Linux and macOS, SIGINT, SIGTERM and SIGHUP request a normal return
/// after terminal cleanup. SIGWINCH requests a repaint. Default SIGTSTP and
/// SIGCONT dispositions enable shell job control. Closing the session restores
/// previous handlers, including inherited ignores temporarily replaced for
/// SIGINT, SIGTERM, SIGHUP and SIGWINCH. If terminal output stalls, restoring
/// input settings takes priority over sending all display cleanup sequences.
/// Keep the native library loaded for the process lifetime.
/// Use [run] in an embedded host or when another runtime manages these signals.
/// Windows installs no signal handlers.
///
/// On all platforms, an isolated Ctrl+C after 500 ms of silence inside an
/// unfinished bracketed paste exits the session, even when
/// [App::quit_on_ctrl_c] is false. A normal pasted Ctrl+C remains paste data.
pub fn run_standalone(app: &mut impl App, options: Options) -> Result<()> {
    drive(app, options, None, true)
}

/// Combine [run_standalone] signal handling and paste recovery with
/// [run_with_waker] notifications.
pub fn run_standalone_with_waker(
    app: &mut impl App,
    options: Options,
    waker: &Waker,
) -> Result<()> {
    drive(app, options, Some(waker), true)
}

fn drive(
    app: &mut impl App,
    options: Options,
    waker: Option<&Waker>,
    standalone: bool,
) -> Result<()> {
    let image_protocol = app.image_protocol();
    image_protocol.validate_sixel_cell(app.sixel_cell())?;
    let mut session = SessionOptions {
        options,
        image_protocol,
        mouse_options: app.mouse_options(),
        handle_ctrl_c: !app.quit_on_ctrl_c(),
        standalone,
        waker: waker.cloned(),
    }
    .open_with_pacing(app.focused_input(), app.max_redraw_fps())?;
    loop {
        let action = match session.advance(None, Some(app))? {
            SessionStep::Done => break,
            SessionStep::Event {
                event: event @ Event::Mouse { .. },
                pixels,
            } => app.mouse_event(event, pixels),
            SessionStep::Event { event, .. } => app.event(event),
            SessionStep::Tick => app.tick(),
            SessionStep::Wake => app.wake(),
            SessionStep::Draw => {
                let mut frame = session.frame()?;
                app.draw(frame.ui())?;
                frame.present()?;
                Action::Ignore
            }
            SessionStep::Idle => continue,
        };
        match action {
            Action::Redraw => session.request_redraw(),
            Action::Quit => break,
            Action::Ignore => {}
        }
    }
    session.close()
}

impl Mode {
    /// Read the environment color hints used by sessions and pickers.
    /// Does not acquire a terminal or update existing surfaces.
    pub fn detect() -> Self {
        // SAFETY: reads only the process environment, no borrowed output.
        match unsafe { ffi::tidal_terminal_mode() } {
            1 => Self::Indexed,
            2 => Self::Mono,
            _ => Self::Rgb,
        }
    }
}

/// Choose from a searchable list in the terminal. Returns the original,
/// zero-based index, or None on Esc, Ctrl+C or EOF. Up to 16,384 labels,
/// with a combined 1 MiB limit including one NUL separator per label.
/// Use [pick_standalone] for a foreground CLI that owns its signals.
pub fn pick(labels: &[impl AsRef<str>]) -> Result<Option<usize>> {
    pick_with_options(labels, TerminalOptions::default())
}

/// A picker with explicit terminal I/O. Set [TerminalOptions::controlling_tty]
/// to print just the chosen value to a downstream process.
pub fn pick_with_options(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
) -> Result<Option<usize>> {
    choose(labels, term, false, None)
}

/// Like [pick_with_options], with the foreground signal handling and stalled
/// paste recovery of [run_standalone]. An interrupted prompt returns None.
/// Use [TerminalOptions::default] for a full-screen picker on standard I/O.
pub fn pick_standalone(labels: &[impl AsRef<str>], term: TerminalOptions) -> Result<Option<usize>> {
    choose(labels, term, true, None)
}

/// Like [pick_with_options], with a dedicated cancellation [Waker].
/// A notification returns None even when unfocused. A simultaneous
/// selection can still win.
pub fn pick_with_waker(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
    cancel: &Waker,
) -> Result<Option<usize>> {
    choose(labels, term, false, Some(cancel))
}

fn prompt_labels(labels: &[impl AsRef<str>], term: TerminalOptions) -> Result<Vec<u8>> {
    term.validate(false, ImageProtocol::Cells)?;
    super::check_abi()?;
    if labels.is_empty() || labels.len() > 16384 {
        return Err(Error::InvalidLabels);
    }
    super::widgets::pack_labels(labels, super::MAX_TEXT_BYTES)
}

fn choose(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
    standalone: bool,
    cancel: Option<&Waker>,
) -> Result<Option<usize>> {
    let data = prompt_labels(labels, term)?;
    // SAFETY: packed labels and the optional waker live through this call.
    let choice = unsafe {
        ffi::tidal_pick_with_waker(
            data.as_ptr(),
            data.len() as u32,
            Mode::detect() as u32,
            term.flags(standalone),
            term.inline_rows.into(),
            cancel.map_or(std::ptr::null_mut(), Waker::as_ptr),
        )
    };
    match choice as usize {
        0 => Ok(None),
        i if i <= labels.len() => Ok(Some(i - 1)),
        _ => Err(Error::TerminalIo),
    }
}

/// Choose one or more rows using the terminal. Returns original zero-based
/// indices in source order, or None on cancellation. Same limits as [pick].
/// Tab toggles a row. Ctrl+T toggles matching rows. Enter confirms all
/// checks, including hidden ones, or the current row if none are checked.
/// See [crate::MultiPicker] to embed the checklist in your own screen.
pub fn pick_many(labels: &[impl AsRef<str>]) -> Result<Option<Vec<usize>>> {
    pick_many_with_options(labels, TerminalOptions::default())
}

/// Like [pick_many] with explicit I/O. Set [TerminalOptions::controlling_tty]
/// to reserve standard input and output for application data.
pub fn pick_many_with_options(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
) -> Result<Option<Vec<usize>>> {
    choose_many(labels, term, false, None)
}

/// Like [pick_many_with_options] with [pick_standalone] signal handling
/// and stalled paste recovery for a foreground CLI.
pub fn pick_many_standalone(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
) -> Result<Option<Vec<usize>>> {
    choose_many(labels, term, true, None)
}

/// Like [pick_many_with_options] with a dedicated cancellation [Waker].
/// Call [Waker::notify] to request cancellation from another thread.
/// A simultaneous selection can still win.
pub fn pick_many_with_waker(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
    cancel: &Waker,
) -> Result<Option<Vec<usize>>> {
    choose_many(labels, term, false, Some(cancel))
}

fn choose_many(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
    standalone: bool,
    cancel: Option<&Waker>,
) -> Result<Option<Vec<usize>>> {
    let data = prompt_labels(labels, term)?;
    let indices =
        super::widgets::read_indices(labels.len(), labels.len(), Error::TerminalIo, |out| {
            // SAFETY: labels and the optional waker stay alive for the call. The
            // disjoint output has one writable word per label. Nothing is retained.
            unsafe {
                ffi::tidal_pick_many(
                    data.as_ptr(),
                    data.len() as u32,
                    Mode::detect() as u32,
                    term.flags(standalone),
                    term.inline_rows.into(),
                    cancel.map_or(std::ptr::null_mut(), Waker::as_ptr),
                    out.as_mut_ptr(),
                    out.len() as u32,
                )
            }
        })?;
    Ok((!indices.is_empty()).then_some(indices))
}

#[test]
#[cfg(any(target_os = "linux", target_os = "macos", windows))]
fn controlling_terminal_options() {
    let mut term = TerminalOptions {
        controlling_tty: true,
        inline_rows: 0,
    };
    assert_eq!(term.validate(false, ImageProtocol::Cells), Ok(()));
    assert_eq!(term.validate(true, ImageProtocol::Auto), Ok(()));
    for protocol in [ImageProtocol::Kitty, ImageProtocol::Sixel] {
        assert_eq!(TerminalOptions::default().validate(false, protocol), Ok(()));
        assert_eq!(
            term.validate(false, protocol),
            Err(Error::InvalidTerminalOptions)
        );
    }
    term.inline_rows = 6;
    for controlling in [false, true] {
        term.controlling_tty = controlling;
        let result = term.validate(false, ImageProtocol::Cells);
        #[cfg(windows)]
        assert_eq!(result, Err(Error::InvalidTerminalOptions));
        #[cfg(unix)]
        assert_eq!(result, Ok(()));
    }
}

#[test]
fn mouse_flags_require_reporting() {
    assert_eq!(MouseOptions::default().flags(false), Ok(0));
    for (pixels, expected) in [
        (MousePixelMode::Off, 0),
        (MousePixelMode::Auto, 0x200),
        (MousePixelMode::ZeroBased, 0x400),
        (MousePixelMode::OneBased, 0x800),
    ] {
        for hover in [false, true] {
            let options = MouseOptions { hover, pixels };
            assert_eq!(
                options.flags(true),
                Ok(expected | if hover { 0x100 } else { 0 })
            );
            if options != MouseOptions::default() {
                assert_eq!(options.flags(false), Err(Error::InvalidTerminalOptions));
            }
        }
    }
}
