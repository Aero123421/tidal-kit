//! Deterministic transitions driven by the caller's clock.
use crate::{check_abi, ffi, Error, Result, Tidal};

/// Cubic Bézier timing from (0, 0) to (1, 1). Time is the x coordinate.
/// The default is CSS ease.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Bezier {
    x1: f64,
    y1: f64,
    x2: f64,
    y2: f64,
}

impl Default for Bezier {
    fn default() -> Self {
        Self::EASE
    }
}

impl Bezier {
    pub const LINEAR: Self = Self {
        x1: 0.,
        y1: 0.,
        x2: 1.,
        y2: 1.,
    };
    pub const EASE: Self = Self {
        x1: 0.25,
        y1: 0.1,
        x2: 0.25,
        y2: 1.,
    };
    pub const EASE_IN: Self = Self {
        x1: 0.42,
        ..Self::LINEAR
    };
    pub const EASE_OUT: Self = Self {
        x2: 0.58,
        ..Self::LINEAR
    };
    pub const EASE_IN_OUT: Self = Self {
        x1: 0.42,
        x2: 0.58,
        ..Self::LINEAR
    };

    /// Both x coordinates must be in 0..=1. The y coordinates can overshoot,
    /// up to magnitude 65536. All coordinates must be finite.
    pub fn new(x1: f64, y1: f64, x2: f64, y2: f64) -> Result<Self> {
        let curve = Self { x1, y1, x2, y2 };
        curve.at(0.5)?; // Validate with the native solver.
        Ok(curve)
    }

    /// Evaluate at finite progress clamped to 0..=1. Output may overshoot.
    pub fn at(self, progress: f64) -> Result<f64> {
        check_abi()?;
        let mut out = 0.;
        // SAFETY: the C-layout curve and separate output live for this call.
        if unsafe { ffi::tidal_ease(&self, progress, &mut out) } != 1 {
            return Err(Error::InvalidMotion);
        }
        Ok(out)
    }
}

/// The value to paint and whether another draw would advance the transition.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct MotionSample {
    pub value: f64,
    pub active: bool,
}

/// One animated scalar. Supply monotonic seconds and keep this value between
/// draws. Retargeting starts at the current interpolated value.
///
/// ```
/// use tidal_kit::{Bezier, Transition};
/// let mut level = Transition::new(0.)?;
/// level.retarget_with_curve(1., 100., 2., Bezier::LINEAR)?;
/// assert_eq!(level.sample(2.)?.value, 50.);
/// level.retarget(2., 0., 1.)?;
/// assert_eq!(level.sample(2.)?.value, 50.);
/// assert!(!level.sample(3.)?.active);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[repr(C)]
#[derive(Debug, Clone)]
pub struct Transition {
    from: f64,
    target: f64,
    start: f64,
    duration: f64,
    curve: Bezier,
}

impl Transition {
    /// Start at rest. Initial and target values must be finite with magnitude
    /// at most 1e100.
    pub fn new(value: f64) -> Result<Self> {
        check_abi()?;
        let mut state = Self {
            from: 0.,
            target: 0.,
            start: 0.,
            duration: 0.,
            curve: Bezier::EASE,
        };
        // SAFETY: writable C-layout state is exposed only on success.
        if unsafe { ffi::tidal_transition_init(&mut state, value) } != 1 {
            return Err(Error::InvalidMotion);
        }
        Ok(state)
    }

    /// Set a target using [Bezier::EASE]. Time and duration are finite,
    /// nonnegative seconds. A zero duration snaps to the target.
    pub fn retarget(&mut self, now: f64, target: f64, duration: f64) -> Result<()> {
        self.retarget_with_curve(now, target, duration, Bezier::EASE)
    }

    /// Like [Self::retarget] with an explicit curve. Repeating the same
    /// target, duration and curve leaves the original timeline running.
    pub fn retarget_with_curve(
        &mut self,
        now: f64,
        target: f64,
        duration: f64,
        curve: Bezier,
    ) -> Result<()> {
        // SAFETY: exclusive initialized state and separate borrowed curve.
        if unsafe { ffi::tidal_transition_retarget(self, now, target, duration, &curve) } != 1 {
            return Err(Error::InvalidMotion);
        }
        Ok(())
    }

    /// Sample at a finite nonnegative time in seconds. Completion settles
    /// the transition, even if a subsequent sample uses an earlier time.
    pub fn sample(&mut self, now: f64) -> Result<MotionSample> {
        self.sample_with_preference(now, false)
    }

    /// Sample with the clock and motion preference from [Tidal::frame_info].
    pub fn sample_frame(&mut self, frame: FrameInfo) -> Result<MotionSample> {
        self.sample_with_preference(frame.seconds, frame.reduced_motion)
    }

    /// With reduced motion, settle immediately so changing the preference
    /// back cannot replay the animation.
    pub fn sample_with_preference(
        &mut self,
        now: f64,
        reduced_motion: bool,
    ) -> Result<MotionSample> {
        let mut value = 0.;
        // SAFETY: exclusive state and disjoint output. No pointers are retained.
        let active =
            unsafe { ffi::tidal_transition_sample(self, now, reduced_motion.into(), &mut value) };
        match active {
            0 | 1 => Ok(MotionSample {
                value,
                active: active == 1,
            }),
            _ => Err(Error::InvalidMotion),
        }
    }
}

/// Stable throughout one [crate::App::draw], including on [crate::TestScreen].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct FrameInfo {
    /// Monotonic elapsed seconds since startup, including time unfocused.
    pub seconds: f64,
    pub focused: bool,
    pub reduced_motion: bool,
}

impl Tidal {
    /// Clock and preferences for the current app draw. A standalone grid
    /// has no prepared frame and returns None.
    pub fn frame_info(&self) -> Option<FrameInfo> {
        if let Some(frame) = self.manual_clock.as_ref().and_then(|clock| clock.get()) {
            return Some(frame.info);
        }
        let mut raw = ffi::Frame::default();
        // SAFETY: read-only query of the live context into separate storage.
        let ok = unsafe { ffi::tidal_frame_info(self.ctx.as_ptr(), &mut raw) };
        (ok == 1).then_some(FrameInfo {
            seconds: raw.seconds,
            focused: raw.focused != 0,
            reduced_motion: raw.reduced_motion != 0,
        })
    }

    /// Request one more draw at 1..=240 fps without changing ticks or wakes.
    /// Request again while motion is active. The fastest request in a draw
    /// wins. [crate::App::max_redraw_fps] also limits these draws.
    /// Any earlier redraw replaces this request. Returns false while unfocused
    /// or motion is reduced, and errors outside a draw or for invalid fps.
    pub fn request_frame(&mut self, fps: u32) -> Result<bool> {
        if !(1..=240).contains(&fps) {
            return Err(Error::InvalidFrameRequest);
        }
        if let Some(clock) = &self.manual_clock {
            let mut frame = clock.get().ok_or(Error::InvalidFrameRequest)?;
            if !frame.info.focused || frame.info.reduced_motion {
                return Ok(false);
            }
            frame.fps = frame.fps.max(fps);
            clock.set(Some(frame));
            return Ok(true);
        }
        // SAFETY: the native call only updates this live, exclusive context.
        match unsafe { ffi::tidal_request_frame(self.ctx.as_ptr(), fps) } {
            0 => Ok(false),
            1 => Ok(true),
            _ => Err(Error::InvalidFrameRequest),
        }
    }
}
