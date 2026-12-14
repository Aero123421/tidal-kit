//! Numeric chart axes for irregularly spaced samples.
use crate::{check_abi, ffi, Error, Result};
use std::mem::MaybeUninit;

/// One projected sample from [Scale::points]. Coordinates retain subpixel precision.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct SeriesPoint {
    pub x: f64,
    pub y: f64,
    index: u32,
    start: u32,
}

impl SeriesPoint {
    /// Original source row, including any preceding gaps or offscreen rows.
    pub const fn index(self) -> usize {
        self.index as usize
    }

    /// Start a new stroke here. Always true for the first point and after gaps.
    pub const fn move_to(self) -> bool {
        self.start != 0
    }
}

/// A bounded mapping from data values (domain) to screen positions (range).
/// Both pairs must have distinct finite endpoints. Either pair can descend.
/// Endpoints map exactly. Values can coincide at the resolution of an f64.
///
/// ```
/// use tidal_kit::Scale;
/// let time = Scale::linear((0., 20.), (2., 82.))?;
/// assert_eq!(time.project(5.), Some(22.));
/// assert_eq!(time.invert(22.), Some(5.));
/// assert_eq!(time.invert(1.), None); // left margin
/// let mut labels = [0.; 5];
/// assert_eq!(time.ticks(&mut labels), &[0., 5., 10., 15., 20.]);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Scale {
    domain_start: f64,
    domain_end: f64,
    range_start: f64,
    range_end: f64,
    kind: u32,
    reserved: u32,
}

impl Scale {
    /// Maximum number of labels returned by [Self::ticks].
    pub const MAX_TICKS: usize = 256;
    /// Maximum number of values per batch, including gaps.
    pub const MAX_SAMPLES: usize = 1 << 20;

    /// Create a linear axis. Invalid endpoints return [Error::InvalidScale].
    pub fn linear(domain: (f64, f64), range: (f64, f64)) -> Result<Self> {
        Self::new(0, domain, range)
    }

    /// Create a logarithmic axis. Both domain endpoints must be positive.
    /// The screen range can include zero and negative positions.
    pub fn log(domain: (f64, f64), range: (f64, f64)) -> Result<Self> {
        Self::new(1, domain, range)
    }

    fn new(kind: u32, domain: (f64, f64), range: (f64, f64)) -> Result<Self> {
        check_abi()?;
        let mut scale = MaybeUninit::uninit();
        // SAFETY: exclusive output storage matches the C record.
        let ok = unsafe {
            ffi::tidal_scale_init(
                scale.as_mut_ptr(),
                kind,
                domain.0,
                domain.1,
                range.0,
                range.1,
            )
        };
        if ok != 1 {
            return Err(Error::InvalidScale);
        }
        // SAFETY: success initializes the complete record, including reserved.
        Ok(unsafe { scale.assume_init() })
    }

    /// Data endpoints, in the order supplied at construction.
    pub fn domain(&self) -> (f64, f64) {
        (self.domain_start, self.domain_end)
    }

    /// Screen endpoints, in the order supplied at construction.
    pub fn range(&self) -> (f64, f64) {
        (self.range_start, self.range_end)
    }

    /// Map to screen coordinates. Nonfinite or out-of-domain values return None.
    pub fn project(&self, value: f64) -> Option<f64> {
        let mut out = 0.;
        // SAFETY: immutable C record and disjoint output live through the call.
        let ok = unsafe { ffi::tidal_scale_project(self, value, &mut out) };
        (ok == 1).then_some(out)
    }

    /// Read a value at a screen position. Returns None outside the range.
    pub fn invert(&self, position: f64) -> Option<f64> {
        let mut out = 0.;
        // SAFETY: immutable C record and disjoint output live through the call.
        let ok = unsafe { ffi::tidal_scale_invert(self, position, &mut out) };
        (ok == 1).then_some(out)
    }

    /// Write distinct tick values in domain order using up to 256 slots.
    /// Linear and narrow log axes use decimal steps. Wider log axes use
    /// decades with subdivisions when space permits. A single slot gets the
    /// start. With more space, the fallback is both endpoints.
    pub fn ticks<'a>(&self, out: &'a mut [f64]) -> &'a [f64] {
        let capacity = out.len().min(Self::MAX_TICKS);
        if capacity == 0 {
            return &[];
        }
        // SAFETY: the output is exclusive and has at least capacity slots.
        let n = unsafe { ffi::tidal_scale_ticks(self, out.as_mut_ptr(), capacity as u32) };
        out.get(..n as usize).unwrap_or_default()
    }

    /// Find the original row nearest a screen position on this x axis.
    /// Checks up to [Self::MAX_SAMPLES] finite, nondecreasing x values on
    /// each call. Ties choose the first row. A row with missing y is still
    /// inspectable. Returns None outside the range or with no visible rows.
    pub fn nearest(&self, xs: &[f64], position: f64) -> Result<Option<usize>> {
        if xs.len() > Self::MAX_SAMPLES {
            return Err(Error::InvalidScale);
        }
        // SAFETY: read-only scale and bounded input live through the call.
        let row = unsafe { ffi::tidal_series_nearest(self, xs.as_ptr(), xs.len() as u32, position) }
            as usize;
        if row > xs.len() {
            return Err(Error::InvalidScale);
        }
        Ok((row < xs.len()).then_some(row))
    }

    /// Project a series with finite, nondecreasing x values in source order.
    /// Each rounded x column retains its first, minimum, maximum and last
    /// visible samples without duplicates. Nonfinite and out-of-domain y
    /// values break the stroke. Other runs in the same column may disappear.
    /// Use [Self::nearest] for inspection and the original data for analysis.
    ///
    /// ```
    /// use tidal_kit::Scale;
    /// let time = Scale::linear((0., 10.), (0., 120.))?;
    /// let pressure = Scale::log((1., 100.), (60., 0.))?;
    /// let xs = [0., 2., 3., 10.];
    /// let p = time.points(&pressure, &xs, &[5., 10., f64::NAN, 20.])?;
    /// assert_eq!(p.len(), 3);
    /// assert!(p[2].move_to() && p[2].index() == 3);
    /// assert_eq!(time.nearest(&xs, 36.)?, Some(2)); // inspect a gap
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn points(&self, y: &Scale, xs: &[f64], ys: &[f64]) -> Result<Vec<SeriesPoint>> {
        let mut out = Vec::new();
        self.points_into(y, xs, ys, &mut out)?;
        Ok(out)
    }

    /// Reuse a vector for [Self::points] across redraws. Clears the output
    /// even on error. Both arrays must have the same length up to 1,048,576.
    pub fn points_into(
        &self,
        y: &Scale,
        xs: &[f64],
        ys: &[f64],
        out: &mut Vec<SeriesPoint>,
    ) -> Result<()> {
        out.clear();
        if xs.len() > Self::MAX_SAMPLES || xs.len() != ys.len() {
            return Err(Error::InvalidScale);
        }
        if xs.is_empty() {
            return Ok(());
        }
        // A few hundred columns usually fit in the first pass. The native
        // function reports the full count even on a short write.
        let mut needed = xs.len().min(1024);
        loop {
            out.try_reserve_exact(needed)
                .map_err(|_| Error::Allocation)?;
            let capacity = out.capacity().min(xs.len());
            // SAFETY: both inputs are read-only, bounded and equally long.
            // The exclusive output has room for capacity C-layout points.
            let n = unsafe {
                ffi::tidal_series_points(
                    self,
                    y,
                    xs.as_ptr(),
                    ys.as_ptr(),
                    xs.len() as u32,
                    out.as_mut_ptr(),
                    capacity as u32,
                )
            } as usize;
            if n > xs.len() {
                return Err(Error::InvalidScale);
            }
            if n <= capacity {
                // SAFETY: success initialized all n records, with no overlap.
                unsafe { out.set_len(n) };
                return Ok(());
            }
            needed = n;
        }
    }

    /// Project up to [Self::MAX_SAMPLES] values in one native call. The output
    /// must have the same length. Missing and out-of-domain values become NaN
    /// at their original indices. Invalid lengths leave the output unchanged.
    pub fn project_into(&self, values: &[f64], out: &mut [f64]) -> Result<()> {
        self.map(Some(values), out, false)
    }

    /// Like [Self::project_into], mapping positions back to data values.
    pub fn invert_into(&self, positions: &[f64], out: &mut [f64]) -> Result<()> {
        self.map(Some(positions), out, true)
    }

    /// Overwrite values with positions, preserving gaps as in [Self::project_into].
    pub fn project_in_place(&self, values: &mut [f64]) -> Result<()> {
        self.map(None, values, false)
    }

    /// Overwrite positions with data values. Off-axis positions become NaN.
    pub fn invert_in_place(&self, positions: &mut [f64]) -> Result<()> {
        self.map(None, positions, true)
    }

    fn map(&self, input: Option<&[f64]>, out: &mut [f64], inverse: bool) -> Result<()> {
        let count = out.len();
        if count > Self::MAX_SAMPLES || input.is_some_and(|src| src.len() != count) {
            return Err(Error::InvalidScale);
        }
        if count == 0 {
            return Ok(());
        }
        let dst = out.as_mut_ptr();
        let src = input.map_or(dst.cast_const(), |values| values.as_ptr());
        // SAFETY: equal lengths and exclusive output. Separate slices cannot
        // overlap. In-place mode uses the same pointer for both, allowed by C.
        if unsafe { ffi::tidal_scale_map(self, src, dst, count as u32, inverse.into()) } == 1 {
            Ok(())
        } else {
            Err(Error::InvalidScale)
        }
    }
}
