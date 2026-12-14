//! Owned, reusable vector contours for the RGB canvas.
use crate::{pixel_ffi as ffi, pixels, Error, Gradient, PixelCanvas, PixelError, Result};
use std::{ffi::c_void, ptr::NonNull};

/// One path instruction in local coordinates. Each contour starts with
/// [Self::move_to] or [Self::arc], including after [Self::close].
/// The slice of commands is needed only during compilation.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PathCommand {
    // Keep all coordinates initialized so a slice can go directly to C.
    kind: u32,
    points: [f32; 6],
}

impl PathCommand {
    pub const fn move_to(x: f32, y: f32) -> Self {
        Self {
            kind: 0,
            points: [x, y, 0., 0., 0., 0.],
        }
    }
    pub const fn line_to(x: f32, y: f32) -> Self {
        Self {
            kind: 1,
            points: [x, y, 0., 0., 0., 0.],
        }
    }
    /// Quadratic Bézier with control (cx, cy) and endpoint (x, y).
    pub const fn quadratic_to(cx: f32, cy: f32, x: f32, y: f32) -> Self {
        Self {
            kind: 2,
            points: [cx, cy, x, y, 0., 0.],
        }
    }
    /// Cubic Bézier with two controls followed by endpoint (x, y).
    pub const fn cubic_to(cx1: f32, cy1: f32, cx2: f32, cy2: f32, x: f32, y: f32) -> Self {
        Self {
            kind: 3,
            points: [cx1, cy1, cx2, cy2, x, y],
        }
    }
    /// Trace an ellipse centered at (cx, cy) with positive radii rx and ry.
    /// Angles are radians from the right, positive clockwise. The signed sweep
    /// spans at most one turn. Start a new contour at the arc's first point or
    /// connect an open contour to it, even with zero sweep.
    pub const fn arc(cx: f32, cy: f32, rx: f32, ry: f32, start: f32, sweep: f32) -> Self {
        Self {
            kind: 5,
            points: [cx, cy, rx, ry, start, sweep],
        }
    }
    /// Join the current contour back to its first point.
    pub const fn close() -> Self {
        Self {
            kind: 4,
            points: [0.; 6],
        }
    }
}

/// Affine map from path coordinates to device pixels. Operations apply
/// in written order. The default is the identity. Coefficients, input
/// coordinates and transformed points must be finite and within ±1,048,576.
#[repr(C)]
#[derive(Debug, Clone, Copy, PartialEq)]
#[must_use]
pub struct Transform {
    pub a: f32,
    pub b: f32,
    pub c: f32,
    pub d: f32,
    pub tx: f32,
    pub ty: f32,
}

impl Default for Transform {
    fn default() -> Self {
        Self::IDENTITY
    }
}

impl Transform {
    pub const IDENTITY: Self = Self {
        a: 1.,
        b: 0.,
        c: 0.,
        d: 1.,
        tx: 0.,
        ty: 0.,
    };

    /// Map a point to `(a*x + c*y + tx, b*x + d*y + ty)` without validation.
    /// Use [Self::try_apply] to enforce native path coordinate limits.
    pub fn apply(self, x: f32, y: f32) -> (f32, f32) {
        (
            self.a * x + self.c * y + self.tx,
            self.b * x + self.d * y + self.ty,
        )
    }

    /// Map a point, checking the matrix, input and output against path limits.
    pub fn try_apply(self, x: f32, y: f32) -> Result<(f32, f32)> {
        pixels::check_abi()?;
        let mut out = [0.; 2];
        // SAFETY: repr(C) input and disjoint two-float output live for this call.
        let ok = unsafe { ffi::tidal_pixels_transform_point(&self, x, y, &mut out) };
        (ok == 1)
            .then_some((out[0], out[1]))
            .ok_or(Error::Pixels(PixelError::Path))
    }

    /// Map a displacement such as a drag delta, ignoring translation.
    /// Checks the same coordinate limits as [Self::try_apply].
    pub fn apply_vector(self, dx: f32, dy: f32) -> Result<(f32, f32)> {
        pixels::check_abi()?;
        let mut out = [0.; 2];
        // SAFETY: repr(C) input and disjoint two-float output live for this call.
        let ok = unsafe { ffi::tidal_pixels_transform_vector(&self, dx, dy, &mut out) };
        (ok == 1)
            .then_some((out[0], out[1]))
            .ok_or(Error::Pixels(PixelError::Path))
    }

    /// Reverse the mapping. Returns [PixelError::Path] for a singular matrix
    /// or if the matrix or inverse exceeds path limits. Near-singular matrices
    /// can amplify rounding errors.
    pub fn inverse(self) -> Result<Self> {
        pixels::check_abi()?;
        let mut out = Self::IDENTITY;
        // SAFETY: separate repr(C) matrices live for the duration of the call.
        let ok = unsafe { ffi::tidal_pixels_transform_inverse(&self, &mut out) };
        (ok == 1)
            .then_some(out)
            .ok_or(Error::Pixels(PixelError::Path))
    }

    /// Apply this transform first, then next.
    pub fn then(self, next: Self) -> Self {
        let (tx, ty) = next.apply(self.tx, self.ty);
        Self {
            a: next.a * self.a + next.c * self.b,
            b: next.b * self.a + next.d * self.b,
            c: next.a * self.c + next.c * self.d,
            d: next.b * self.c + next.d * self.d,
            tx,
            ty,
        }
    }

    pub fn translate(self, x: f32, y: f32) -> Self {
        self.then(Self {
            tx: x,
            ty: y,
            ..Self::IDENTITY
        })
    }

    pub fn scale(self, x: f32, y: f32) -> Self {
        self.then(Self {
            a: x,
            d: y,
            ..Self::IDENTITY
        })
    }

    /// Rotate around the origin. Positive angles turn clockwise on screen.
    pub fn rotate(self, radians: f32) -> Self {
        let (sin, cos) = radians.sin_cos();
        self.then(Self {
            a: cos,
            b: sin,
            c: -sin,
            d: cos,
            ..Self::IDENTITY
        })
    }
}

/// Inclusive device-space extents. A point or line may have zero span.
#[repr(C)]
#[derive(Debug, Clone, Copy, Default, PartialEq)]
pub struct PathBounds {
    pub min_x: f64,
    pub min_y: f64,
    pub max_x: f64,
    pub max_y: f64,
}

impl PathBounds {
    /// A quick rejection test. A point inside the box can still miss the path.
    pub fn contains(self, x: f64, y: f64) -> bool {
        self.min_x <= x && x <= self.max_x && self.min_y <= y && y <= self.max_y
    }
}

/// Closest point on the transformed, flattened centerline.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PathNearest {
    pub x: f32,
    pub y: f32,
    /// Euclidean distance in device pixels before rounding x and y to f32.
    pub distance: f64,
    /// Fraction along this segment, zero for a collapsed segment.
    pub t: f64,
    /// Zero-based across contours, counting explicit closing segments.
    pub segment: usize,
}

/// Which parts of overlapping contours count as interior.
#[repr(u32)]
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub enum FillRule {
    /// Every boundary crossing toggles inside and outside.
    #[default]
    EvenOdd = 0,
    /// Oppositely oriented contours cancel.
    NonZero = 1,
}

/// A compiled path owns its flattened vertices independently of the commands
/// and surfaces. Keep it across redraws and use the same transform for
/// painting and hit testing.
///
/// ```
/// use tidal_kit::{FillRule, PathCommand as P, PixelSurface, Transform, VectorPath};
/// let marker = VectorPath::new(&[
///     P::move_to(0., -4.), P::line_to(4., 3.), P::line_to(-4., 3.), P::close(),
/// ])?;
/// let mut image = PixelSurface::new(32, 24)?;
/// let pose = Transform::IDENTITY.scale(2., 2.).translate(16., 12.);
/// image.canvas().fill_path(&marker, pose, FillRule::EvenOdd, 0x55cddd, 255)?;
/// assert!(marker.contains(16., 12., pose, FillRule::EvenOdd)?);
/// # Ok::<(), tidal_kit::Error>(())
/// ```
pub struct VectorPath {
    handle: NonNull<c_void>,
}

impl Drop for VectorPath {
    fn drop(&mut self) {
        // SAFETY: the path is uniquely owned and no operation can outlive it.
        unsafe { ffi::tidal_pixels_path_destroy(self.handle.as_ptr()) }
    }
}

impl VectorPath {
    /// Compile with a flatness tolerance of 0.2 path units.
    pub fn new(commands: &[PathCommand]) -> Result<Self> {
        Self::with_tolerance(commands, 0.2)
    }

    /// Supply 1..=1024 commands and tolerance 0.001..=4096 in local units.
    /// A smaller tolerance retains detail at large scales. Invalid commands,
    /// more than 1024 flattened vertices or allocation failure return
    /// [PixelError::Path].
    pub fn with_tolerance(commands: &[PathCommand], tolerance: f32) -> Result<Self> {
        if !(1..=1024).contains(&commands.len()) {
            return Err(Error::Pixels(PixelError::Path));
        }
        pixels::check_abi()?;
        // SAFETY: commands has C layout and a checked count. The native
        // compiler copies the geometry, retaining no command pointers.
        let ptr = unsafe {
            ffi::tidal_pixels_path_create(commands.as_ptr(), commands.len() as u32, tolerance)
        };
        let handle = NonNull::new(ptr).ok_or(Error::Pixels(PixelError::Path))?;
        Ok(Self { handle })
    }

    /// Device bounds of the flattened segments. Isolated moves contribute
    /// nothing. Returns `None` if the path has no segments.
    pub fn bounds(&self, transform: Transform) -> Result<Option<PathBounds>> {
        self.query_bounds(transform, 0.)
    }

    /// Expand [Self::bounds] by half the stroke width in device pixels,
    /// including round caps and joins. Width must be positive and at most 16,384.
    pub fn stroke_bounds(&self, transform: Transform, width: f32) -> Result<Option<PathBounds>> {
        if width == 0. {
            return Err(Error::Pixels(PixelError::Path));
        }
        self.query_bounds(transform, width)
    }

    fn query_bounds(&self, transform: Transform, width: f32) -> Result<Option<PathBounds>> {
        let mut out = PathBounds::default();
        // SAFETY: the path and transform remain live and the repr(C) output is exclusive.
        let status = unsafe {
            ffi::tidal_pixels_path_bounds(self.handle.as_ptr(), &transform, width, &mut out)
        };
        Ok(hit(status)?.then_some(out))
    }

    /// Snap a device point to the closest segment, ignoring width, clip and
    /// opacity. Only explicit closes contribute a final edge. The first segment
    /// wins ties. Returns `None` if there are no segments.
    ///
    /// ```
    /// use tidal_kit::{PathCommand as P, Transform, VectorPath};
    /// let wire = VectorPath::new(&[P::move_to(0., 0.), P::line_to(10., 0.)])?;
    /// let view = Transform::IDENTITY.scale(2., 4.).translate(20., 10.);
    /// let snap = wire.nearest(32., 13., view)?.unwrap();
    /// assert_eq!(snap.distance, 3.);
    /// let local = view.inverse()?;
    /// assert_eq!(local.try_apply(snap.x, snap.y)?, (6., 0.));
    /// assert_eq!(local.apply_vector(4., -4.)?, (2., -1.));
    /// # Ok::<(), tidal_kit::Error>(())
    /// ```
    pub fn nearest(&self, x: f32, y: f32, transform: Transform) -> Result<Option<PathNearest>> {
        let mut out = ffi::PathNearest::default();
        // SAFETY: the path and transform remain live and the repr(C) output is exclusive.
        let status = unsafe {
            ffi::tidal_pixels_path_nearest(self.handle.as_ptr(), &transform, x, y, &mut out)
        };
        Ok(hit(status)?.then_some(PathNearest {
            x: out.x,
            y: out.y,
            distance: out.distance,
            t: out.t,
            segment: out.segment as usize,
        }))
    }

    /// Test a device point against the fill, ignoring opacity and clips.
    /// Open contours are implicitly closed.
    pub fn contains(&self, x: f32, y: f32, transform: Transform, rule: FillRule) -> Result<bool> {
        // SAFETY: read-only use of a live path and a borrowed repr(C) transform.
        hit(unsafe {
            ffi::tidal_pixels_path_contains(self.handle.as_ptr(), &transform, rule as u32, x, y)
        })
    }

    /// Test a device point against a stroke, ignoring opacity and clips.
    /// Width is in device pixels, independent of the path transform.
    pub fn contains_stroke(
        &self,
        x: f32,
        y: f32,
        transform: Transform,
        width: f32,
    ) -> Result<bool> {
        // SAFETY: read-only use of a live path and a borrowed repr(C) transform.
        hit(unsafe {
            ffi::tidal_pixels_path_contains_stroke(self.handle.as_ptr(), &transform, width, x, y)
        })
    }
}

fn hit(status: i32) -> Result<bool> {
    match status {
        0 => Ok(false),
        1 => Ok(true),
        _ => Err(Error::Pixels(PixelError::Path)),
    }
}

impl PixelCanvas<'_> {
    /// Fill all contours, implicitly closing open ones for this operation.
    pub fn fill_path(
        &mut self,
        path: &VectorPath,
        transform: Transform,
        rule: FillRule,
        rgb: u32,
        alpha: u8,
    ) -> Result<()> {
        // SAFETY: the live exclusive canvas is disjoint from the borrowed
        // immutable path and transform. Neither pointer is retained.
        pixels::drawn(unsafe {
            ffi::tidal_pixels_fill_path(
                self.ctx(),
                path.handle.as_ptr(),
                &transform,
                rule as u32,
                rgb,
                alpha.into(),
            )
        })
    }

    /// Stroke with round joins and caps. Width must be positive and at most
    /// 16,384 device pixels. Scaling the path does not scale the width.
    pub fn stroke_path(
        &mut self,
        path: &VectorPath,
        transform: Transform,
        width: f32,
        rgb: u32,
        alpha: u8,
    ) -> Result<()> {
        // SAFETY: exclusive canvas and read-only geometry, as for fill_path.
        pixels::drawn(unsafe {
            ffi::tidal_pixels_stroke_path(
                self.ctx(),
                path.handle.as_ptr(),
                &transform,
                width,
                rgb,
                alpha.into(),
            )
        })
    }

    /// Fill as in [Self::fill_path]. The transform moves only the path.
    pub fn fill_gradient(
        &mut self,
        path: &VectorPath,
        transform: Transform,
        rule: FillRule,
        paint: &Gradient,
        alpha: u8,
    ) -> Result<()> {
        // SAFETY: the live exclusive canvas is disjoint from the borrowed
        // immutable path, transform and paint. No pointer is retained.
        pixels::drawn(unsafe {
            ffi::tidal_pixels_fill_gradient(
                self.ctx(),
                path.handle.as_ptr(),
                &transform,
                rule as u32,
                paint,
                alpha.into(),
            )
        })
    }

    /// Stroke as in [Self::stroke_path]. The transform moves only the path.
    pub fn stroke_gradient(
        &mut self,
        path: &VectorPath,
        transform: Transform,
        width: f32,
        paint: &Gradient,
        alpha: u8,
    ) -> Result<()> {
        // SAFETY: exclusive canvas and read-only geometry, as for fill_gradient.
        pixels::drawn(unsafe {
            ffi::tidal_pixels_stroke_gradient(
                self.ctx(),
                path.handle.as_ptr(),
                &transform,
                width,
                paint,
                alpha.into(),
            )
        })
    }
}
