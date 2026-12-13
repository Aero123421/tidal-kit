//! Event-driven terminal applications.
use super::{ffi, Error, Event, Mode, Result, Tidal};
use std::{env, ffi::c_void, ptr::NonNull, sync::Arc, time::Duration};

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
    // Headless tests enforce the same option combinations on every host.
    pub(crate) fn validate_session(self, mouse: bool, images: ImageProtocol) -> Result<()> {
        if self.inline_rows > 8192
            || (self.inline_rows != 0 && mouse)
            || (images == ImageProtocol::Kitty && (self.inline_rows != 0 || self.controlling_tty))
        {
            return Err(Error::InvalidTerminalOptions);
        }
        Ok(())
    }

    fn validate(self, mouse: bool, images: ImageProtocol) -> Result<()> {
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
    /// Request mouse events, including drags and scrolling.
    pub mouse: bool,
    /// Zero disables ticks. Other durations round up to whole milliseconds.
    pub tick_interval: Duration,
}

impl Options {
    pub(crate) fn tick_ms(self) -> Result<u32> {
        u32::try_from(self.tick_interval.as_nanos().div_ceil(1_000_000))
            .map_err(|_| Error::InvalidInterval)
    }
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
    Auto = 1,
    /// Request Kitty Graphics explicitly. Only use on known compatible
    /// terminals. Inline and controlling TTY sessions reject this option.
    Kitty = 2,
}

/// All methods run on the calling thread. Keep callbacks short.
pub trait App {
    /// Choose the image protocol once at startup. The default is
    /// [ImageProtocol::Cells]. Return [ImageProtocol::Auto] to opt in.
    ///
    /// Draw each image again on every frame. The runtime handles presentation
    /// and removes retired images. Up to eight unobscured panes can use pixels.
    /// Overlaid widgets, low memory or monochrome rendering can cause a pane
    /// to use cells. [crate::TestScreen] always draws cells.
    fn image_protocol(&self) -> ImageProtocol {
        ImageProtocol::Cells
    }

    /// Paint the entire surface at its current size. The runtime presents it.
    fn draw(&mut self, ui: &mut Tidal) -> Result<()>;
    fn event(&mut self, event: Event) -> Action;
    /// Called before the first frame, then at most once per interval while focused.
    fn tick(&mut self) -> Action {
        Action::Ignore
    }
    /// Called by [run_with_waker] after one or more notifications, even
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

struct Session(Option<NonNull<c_void>>);

impl Session {
    fn close(&mut self) -> Result<()> {
        if let Some(ptr) = self.0.take() {
            // SAFETY: taking the unique handle prevents a second close in Drop.
            if unsafe { ffi::tidal_app_close(ptr.as_ptr()) } != 1 {
                return Err(Error::TerminalIo);
            }
        }
        Ok(())
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.close();
    }
}

/// Own the chosen terminal until Quit, Ctrl+C, EOF or an error. Requires an interactive
/// terminal. Restoration also runs on unwind. No signal handlers are installed.
/// Use a matching native library from Tidal Kit 2.0.0 or later in the 2.x line.
pub fn run(app: &mut impl App, options: Options) -> Result<()> {
    drive(app, options, None)
}

/// Run with the same terminal ownership and cleanup as [run], delivering
/// notifications through [App::wake]. No tick interval is required. Only
/// one session may run at a time, even when different wakers are supplied.
pub fn run_with_waker(app: &mut impl App, options: Options, waker: &Waker) -> Result<()> {
    drive(app, options, Some(waker))
}

fn drive(app: &mut impl App, options: Options, waker: Option<&Waker>) -> Result<()> {
    let term = options.terminal;
    let images = app.image_protocol();
    term.validate(options.mouse, images)?;
    let interval = options.tick_ms()?;
    let mut ui = Tidal::new(1, 1)?;
    ui.set_mode(default_mode())?;
    // SAFETY: scalar options only. The returned handle is immediately guarded.
    let ptr = NonNull::new(unsafe {
        ffi::tidal_app_open_ex(
            options.mouse.into(),
            interval,
            term.controlling_tty.into(),
            term.inline_rows.into(),
        )
    })
    .ok_or(Error::TerminalUnavailable)?;
    let mut session = Session(Some(ptr));
    let mut action = Action::Ignore;
    while action != Action::Quit {
        let mut words = [0; 6];
        let redraw = (action == Action::Redraw).into();
        // SAFETY: the session is live and exclusive. The optional Arc-backed
        // handle stays borrowed for the entire loop. Zig retains neither it
        // nor the six output words after the call.
        let step = unsafe {
            match waker {
                Some(w) => ffi::tidal_app_next_with_waker(
                    ptr.as_ptr(),
                    redraw,
                    words.as_mut_ptr(),
                    w.0.ptr.as_ptr(),
                ),
                None => ffi::tidal_app_next(ptr.as_ptr(), redraw, words.as_mut_ptr()),
            }
        };
        action = match step {
            0 => break,
            1 => app.event(Event::decode(words.map(u32::from_le))),
            2 => app.tick(),
            4 => app.wake(),
            3 => {
                ui.resize(u32::from_le(words[0]), u32::from_le(words[1]))?;
                if images != ImageProtocol::Cells {
                    // SAFETY: both handles are live and exclusive. This DRAW
                    // has a matching resized surface and no drawing yet.
                    let ready = unsafe {
                        ffi::tidal_app_images(ptr.as_ptr(), ui.ctx.as_ptr(), images as u32)
                    };
                    if ready != 1 {
                        return Err(Error::InvalidTerminalOptions);
                    }
                }
                app.draw(&mut ui)?;
                // SAFETY: the surface and session are live and exclusively owned.
                if unsafe { ffi::tidal_app_present(ptr.as_ptr(), ui.ctx.as_ptr()) } != 1 {
                    return Err(Error::TerminalIo);
                }
                Action::Ignore
            }
            _ => return Err(Error::TerminalIo),
        };
    }
    session.close()
}

fn default_mode() -> Mode {
    if env::var_os("NO_COLOR").is_some_and(|s| !s.is_empty()) {
        Mode::Mono
    } else {
        Mode::Rgb
    }
}

/// Choose from a searchable list in the terminal. Returns the original,
/// zero-based index, or None on Esc, Ctrl+C or EOF. Up to 16,384 labels,
/// with a combined 1 MiB limit including one NUL separator per label.
pub fn pick(labels: &[impl AsRef<str>]) -> Result<Option<usize>> {
    pick_with_options(labels, TerminalOptions::default())
}

/// A picker with explicit terminal I/O. Set [TerminalOptions::controlling_tty]
/// to print just the chosen value to a downstream process.
pub fn pick_with_options(
    labels: &[impl AsRef<str>],
    term: TerminalOptions,
) -> Result<Option<usize>> {
    term.validate(false, ImageProtocol::Cells)?;
    super::check_abi()?;
    if labels.is_empty() || labels.len() > 16384 {
        return Err(Error::InvalidLabels);
    }
    let data = super::widgets::pack_labels(labels, super::MAX_TEXT_BYTES)?;
    // SAFETY: the bounded contiguous label buffer lives through this call.
    let choice = unsafe {
        ffi::tidal_pick_ex(
            data.as_ptr(),
            data.len() as u32,
            default_mode() as u32,
            term.controlling_tty.into(),
            term.inline_rows.into(),
        )
    };
    match choice as usize {
        0 => Ok(None),
        i if i <= labels.len() => Ok(Some(i - 1)),
        _ => Err(Error::TerminalIo),
    }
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
    assert_eq!(
        term.validate(false, ImageProtocol::Kitty),
        Err(Error::InvalidTerminalOptions)
    );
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
