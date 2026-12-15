//! Let an existing event loop own the terminal thread.
use crate::{
    app::duration_ms, ffi, Error, Event, ImageProtocol, Mode, MouseOptions, MousePixelMode,
    MousePixels, Options, Result, Tidal, Waker,
};
use std::{
    ffi::c_void,
    ptr::NonNull,
    sync::{Arc, Mutex, MutexGuard},
    time::Duration,
};

/// Startup settings for a host-driven session. The defaults match [crate::run]
/// with a default [crate::App] configuration.
#[derive(Default, Clone)]
pub struct SessionOptions {
    pub options: Options,
    /// Defaults to [ImageProtocol::Cells]. For a known Sixel terminal, use
    /// a full-screen session and leave room below the image for a footer.
    ///
    /// ```
    /// use tidal_kit::{Error, ImageProtocol, SessionOptions};
    /// let mut options = SessionOptions {
    ///     image_protocol: ImageProtocol::Sixel,
    ///     ..Default::default()
    /// };
    /// // An inline prompt cannot own the full screen.
    /// options.options.terminal.inline_rows = 4;
    /// assert!(matches!(options.open(), Err(Error::InvalidTerminalOptions)));
    /// ```
    pub image_protocol: ImageProtocol,
    pub mouse_options: MouseOptions,
    /// Deliver Ctrl+C as input instead of closing the session.
    pub handle_ctrl_c: bool,
    /// Enable [crate::run_standalone] signal and stalled-paste handling.
    /// Leave false when the host owns process signals.
    pub standalone: bool,
    /// Pass a clone here and notify from the producer after publishing work.
    pub waker: Option<Waker>,
}

impl SessionOptions {
    /// Open the terminal using these settings. Only one session may be live.
    pub fn open(self) -> Result<Session> {
        self.open_with_focused_input(false)
    }

    /// Open with the same input policy as [crate::App::focused_input].
    /// Pass true to suppress input while the terminal reports lost focus.
    pub fn open_with_focused_input(self, focused_input: bool) -> Result<Session> {
        self.open_with_pacing(focused_input, 0)
    }

    /// Combine [crate::App::focused_input] with [crate::App::max_redraw_fps].
    /// Set the limit to zero to leave drawing uncapped or 1..=240 to pace
    /// [Session::request_redraw] and [Tidal::request_frame] together.
    /// A nonzero limit requires a matching native library.
    pub fn open_with_pacing(self, focused_input: bool, max_redraw_fps: u16) -> Result<Session> {
        super::app::validate_redraw_fps(max_redraw_fps)?;
        let term = self.options.terminal;
        term.validate(self.options.mouse, self.image_protocol)?;
        let mut flags =
            term.flags(self.standalone) | self.mouse_options.flags(self.options.mouse)?;
        if self.handle_ctrl_c {
            flags |= 0x10; // TIDAL_HANDLE_CTRL_C
        }
        if focused_input {
            flags |= 0x80; // TIDAL_FOCUSED_INPUT
        }
        flags |= u32::from(max_redraw_fps) << 16; // TIDAL_MAX_REDRAW_FPS_SHIFT
        let interval = self.options.tick_ms()?;
        let mut ui = Tidal::new(1, 1)?;
        ui.set_mode(Mode::detect())?;
        // SAFETY: scalar settings only. No fallible work between acquiring
        // the unique native handle and returning its owner.
        let handle = NonNull::new(unsafe {
            ffi::tidal_app_open_ex(
                self.options.mouse.into(),
                interval,
                flags,
                term.inline_rows.into(),
            )
        })
        .ok_or(Error::TerminalUnavailable)?;
        Ok(Session {
            handle: Some(handle),
            ui,
            images: self.image_protocol,
            sixel_cell: None,
            pixels: self.mouse_options.pixels != MousePixelMode::Off,
            waker: self.waker,
            stop: None,
            redraw: false,
            phase: Phase::Ready,
        })
    }
}

/// A worker's cancellation handle for one [Session]. Clones share the same
/// request. Dropping handles has no effect on the session.
#[derive(Clone)]
pub struct StopHandle(Arc<Mutex<Option<StopTarget>>>);

struct StopTarget {
    ptr: NonNull<c_void>,
    waker: Option<Waker>,
}

// SAFETY: the only operation on ptr from a worker is the native thread-safe
// stop request. Session::close disconnects under the same lock before freeing it.
unsafe impl Send for StopTarget {}

impl StopHandle {
    fn lock(&self) -> MutexGuard<'_, Option<StopTarget>> {
        self.0.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// Request shutdown from any thread. Returns true for the first request
    /// on a live session and false for duplicates or after close. The owner
    /// must still finish any pending draw and poll to [SessionStep::Done],
    /// or call [Session::close] directly. Cleanup can report an I/O error.
    ///
    /// Also signals the configured [Waker] to shorten an idle input wait.
    /// Without one, the native loop checks for cancellation periodically.
    /// This takes a lock and must not be called from a signal handler.
    pub fn request_stop(&self) -> bool {
        let mut slot = self.lock();
        let Some(target) = slot.take() else {
            return false;
        };
        // SAFETY: keep the lock until the request completes so close cannot
        // free the native session between taking the target and using it.
        unsafe { ffi::tidal_app_request_stop(target.ptr.as_ptr()) };
        if let Some(signal) = target.waker {
            let _ = signal.notify();
        }
        true
    }
}

/// One turn of a [Session].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
#[must_use]
pub enum SessionStep {
    /// No work was ready within the poll timeout. Partial input stays buffered.
    Idle,
    /// Terminal input and, only for a precise mouse report, its pixel details.
    Event {
        event: Event,
        pixels: Option<MousePixels>,
    },
    /// Periodic work is due. Ticks pause when unfocused.
    Tick,
    /// Drain pending work. Multiple notifications can share a wake.
    Wake,
    /// Acquire [Session::frame] and present it before polling again.
    Draw,
    /// Input ended or cancellation was requested. The terminal is closed.
    Done,
}

#[derive(PartialEq)]
enum Phase {
    Ready,
    Draw,
    Painting,
}

/// Pull terminal work on the calling thread, without implementing [crate::App].
/// Use [Self::poll] for a bounded wait or [Self::wait] to block. Close
/// explicitly to detect restoration errors. Drop also restores the terminal
/// on early return or panic unwind.
///
/// ```no_run
/// use std::time::Duration;
/// use tidal_kit::{Event, Key, Options, Session, SessionStep, Style};
/// # fn main() -> Result<(), Box<dyn std::error::Error>> {
/// let mut session = Session::open(Options::default())?;
/// let mut status = String::from("r reload   q quit");
/// loop {
///     match session.poll(Duration::from_millis(50))? {
///         SessionStep::Draw => {
///             let mut frame = session.frame()?;
///             let ui = frame.ui();
///             ui.clear(0);
///             ui.text(0, 0, &status, Style::default())?;
///             frame.present()?;
///         }
///         SessionStep::Event { event: Event::Key { key: Key::Character('r'), .. }, .. } => {
///             status = std::fs::read_to_string("status.txt")?;
///             session.request_redraw();
///         }
///         SessionStep::Event { event: Event::Key { key: Key::Character('q'), .. }, .. }
///             | SessionStep::Done => break,
///         _ => {}
///     }
///     // Service the host here, even when the terminal was busy.
/// }
/// session.close()?;
/// # Ok(())
/// # }
/// ```
pub struct Session {
    handle: Option<NonNull<c_void>>,
    ui: Tidal,
    images: ImageProtocol,
    sixel_cell: Option<(u16, u16)>,
    pixels: bool,
    waker: Option<Waker>,
    stop: Option<StopHandle>,
    redraw: bool,
    phase: Phase,
}

impl Session {
    /// Open with standard app options. Use [SessionOptions::open] for
    /// additional features such as a [Waker] or precise pointer reports.
    pub fn open(options: Options) -> Result<Self> {
        SessionOptions {
            options,
            ..Default::default()
        }
        .open()
    }

    /// Get a thread-safe stop handle. Allocates once on first use. Handles
    /// may outlive this session and cannot stop a subsequent session.
    ///
    /// A worker panic does not unwind the UI thread. To exit when the worker
    /// finishes even if it unwinds, request shutdown from a drop guard.
    ///
    /// ```no_run
    /// use tidal_kit::{SessionOptions, SessionStep, StopHandle, Waker};
    /// # fn main() -> Result<(), Box<dyn std::error::Error>> {
    /// struct StopOnExit(StopHandle);
    /// impl Drop for StopOnExit {
    ///     fn drop(&mut self) { self.0.request_stop(); }
    /// }
    /// let mut session = SessionOptions {
    ///     waker: Some(Waker::new()?), ..Default::default()
    /// }.open()?;
    /// let stop = session.stop_handle();
    /// let worker = std::thread::spawn(move || {
    ///     let _guard = StopOnExit(stop);
    ///     std::fs::read_to_string("report.txt")
    /// });
    /// loop {
    ///     match session.wait()? {
    ///         SessionStep::Draw => {
    ///             let mut frame = session.frame()?;
    ///             frame.ui().text(0, 0, "Loading report", Default::default())?;
    ///             frame.present()?;
    ///         }
    ///         SessionStep::Done => break,
    ///         _ => {}
    ///     }
    /// }
    /// let report = worker.join().map_err(|_| "worker panicked")??;
    /// # Ok(())
    /// # }
    /// ```
    pub fn stop_handle(&mut self) -> StopHandle {
        self.stop
            .get_or_insert_with(|| {
                let target = self.handle.map(|ptr| StopTarget {
                    ptr,
                    waker: self.waker.clone(),
                });
                StopHandle(Arc::new(Mutex::new(target)))
            })
            .clone()
    }

    /// Schedule a draw on a subsequent turn. Repeated requests coalesce.
    pub fn request_redraw(&mut self) {
        self.redraw = true;
    }

    /// Supply a known Sixel terminal's exact cell size in pixels before the
    /// first poll and after font changes. A change schedules a fresh draw.
    /// Pass None to return to measured dimensions or the cell fallback.
    /// Only [ImageProtocol::Sixel] accepts a size, with both axes in 1..=256.
    ///
    /// ```no_run
    /// use tidal_kit::{ImageProtocol, SessionOptions};
    /// let mut session = SessionOptions {
    ///     image_protocol: ImageProtocol::Sixel,
    ///     ..Default::default()
    /// }.open()?;
    /// session.set_sixel_cell(Some((12, 24)))?;
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn set_sixel_cell(&mut self, cell: Option<(u16, u16)>) -> Result<()> {
        self.images.validate_sixel_cell(cell)?;
        if self.sixel_cell != cell {
            self.sixel_cell = cell;
            self.request_redraw();
        }
        Ok(())
    }

    /// Wait for at most the requested input timeout. Zero never waits for
    /// input. Positive durations round up to milliseconds (up to u32::MAX).
    /// An idle turn neither forces a draw nor flushes a partial key sequence.
    pub fn poll(&mut self, timeout: Duration) -> Result<SessionStep> {
        self.advance(Some(timeout), None)
    }

    /// Block until input, a wake, a tick, a draw or shutdown.
    pub fn wait(&mut self) -> Result<SessionStep> {
        self.advance(None, None)
    }

    pub(crate) fn advance(
        &mut self,
        timeout: Option<Duration>,
        app: Option<&dyn crate::App>,
    ) -> Result<SessionStep> {
        let Some(ptr) = self.handle else {
            return Ok(SessionStep::Done);
        };
        if self.phase != Phase::Ready {
            // A missing or forgotten frame must never advance native input.
            let _ = self.close();
            return Err(Error::InvalidDraw);
        }
        let timeout = timeout.map(duration_ms).transpose()?;
        let mut words = [0; 6];
        let redraw = std::mem::take(&mut self.redraw).into();
        let waker = self
            .waker
            .as_ref()
            .map_or(std::ptr::null_mut(), Waker::as_ptr);
        // SAFETY: the exclusive session owns its optional signal throughout
        // this call. Neither it nor the six output words are retained.
        let step = unsafe {
            match timeout {
                Some(ms) => {
                    ffi::tidal_app_poll(ptr.as_ptr(), redraw, words.as_mut_ptr(), waker, ms)
                }
                None => {
                    ffi::tidal_app_next_with_waker(ptr.as_ptr(), redraw, words.as_mut_ptr(), waker)
                }
            }
        };
        let result = match step {
            0 => self.close().map(|()| SessionStep::Done),
            1 => {
                let event = Event::decode(words.map(u32::from_le));
                let pixels = if self.pixels && matches!(event, Event::Mouse { .. }) {
                    self.mouse_pixels(ptr)
                } else {
                    None
                };
                Ok(SessionStep::Event { event, pixels })
            }
            2 => Ok(SessionStep::Tick),
            3 => {
                let cell = app.map_or(self.sixel_cell, |a| a.sixel_cell());
                self.prepare(ptr, u32::from_le(words[0]), u32::from_le(words[1]), cell)
            }
            4 => Ok(SessionStep::Wake),
            5 => Ok(SessionStep::Idle),
            _ => Err(Error::TerminalIo),
        };
        if result.is_err() {
            let _ = self.close();
        }
        result
    }

    fn mouse_pixels(&self, ptr: NonNull<c_void>) -> Option<MousePixels> {
        let mut out = [0; 4];
        // SAFETY: copy four words from the current event before the next step.
        let ok = unsafe { ffi::tidal_app_mouse_pixels(ptr.as_ptr(), out.as_mut_ptr()) };
        (ok == 1).then(|| {
            let [x, y, cell_width, cell_height] = out.map(u32::from_le);
            MousePixels {
                x,
                y,
                cell_width,
                cell_height,
            }
        })
    }

    fn prepare(
        &mut self,
        ptr: NonNull<c_void>,
        width: u32,
        height: u32,
        cell: Option<(u16, u16)>,
    ) -> Result<SessionStep> {
        self.images.validate_sixel_cell(cell)?;
        self.ui.resize(width, height)?;
        // SAFETY: both handles are live and exclusive, with matching dimensions.
        let ctx = self.ui.ctx.as_ptr();
        let ok = unsafe {
            match cell {
                Some((w, h)) => {
                    ffi::tidal_app_prepare_sixel_frame(ptr.as_ptr(), ctx, w.into(), h.into())
                }
                None => ffi::tidal_app_prepare_frame(ptr.as_ptr(), ctx, self.images as u32),
            }
        };
        if ok != 1 {
            return Err(Error::InvalidTerminalOptions);
        }
        self.phase = Phase::Draw;
        Ok(SessionStep::Draw)
    }

    /// Borrow the prepared surface once after [SessionStep::Draw]. Paint the
    /// whole frame and call [DrawFrame::present]. Skipping a draw and polling
    /// again closes the terminal and returns [Error::InvalidDraw].
    pub fn frame(&mut self) -> Result<DrawFrame<'_>> {
        if self.phase != Phase::Draw {
            if self.phase == Phase::Painting {
                let _ = self.close();
            }
            return Err(Error::InvalidDraw);
        }
        self.phase = Phase::Painting;
        Ok(DrawFrame {
            revision: self.ui.revision,
            session: self,
        })
    }

    /// Restore the terminal once. Further polls return [SessionStep::Done].
    pub fn close(&mut self) -> Result<()> {
        self.phase = Phase::Ready;
        if let Some(ptr) = self.handle.take() {
            if let Some(stop) = &self.stop {
                stop.lock().take();
            }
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

/// A prepared terminal frame. Dropping it before [Self::present] closes
/// the session without presenting the partial drawing.
#[must_use]
pub struct DrawFrame<'a> {
    session: &'a mut Session,
    revision: usize,
}

impl DrawFrame<'_> {
    /// Paint here, including images and [Tidal::request_frame] calls.
    /// Do not resize or replace this surface.
    pub fn ui(&mut self) -> &mut Tidal {
        &mut self.session.ui
    }

    /// Present once. A stale surface or failed presentation closes the session.
    pub fn present(self) -> Result<()> {
        if self.session.ui.revision != self.revision {
            return Err(Error::InvalidDraw);
        }
        let ptr = self.session.handle.ok_or(Error::InvalidDraw)?;
        // SAFETY: the guard holds the only mutable borrow of this session
        // and its original prepared surface. No pointers are retained.
        if unsafe { ffi::tidal_app_present(ptr.as_ptr(), self.session.ui.ctx.as_ptr()) } != 1 {
            return Err(Error::TerminalIo);
        }
        self.session.phase = Phase::Ready;
        Ok(())
    }
}

impl Drop for DrawFrame<'_> {
    fn drop(&mut self) {
        if self.session.phase == Phase::Painting {
            let _ = self.session.close();
        }
    }
}
