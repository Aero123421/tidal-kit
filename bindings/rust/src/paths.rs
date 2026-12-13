//! Owned, reusable vector contours for the RGB canvas.
use crate::{pixel_ffi as ffi, pixels, Error, PixelCanvas, PixelError, Result};
use std::{ffi::c_void, ptr::NonNull};

/// One path instruction in local coordinates. Each contour starts with
/// [Self::move_to]. After [Self::close], start another contour before adding
/// segments. The slice of commands is needed only during compilation.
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

    /// Map a point to `(a*x + c*y + tx, b*x + d*y + ty)`.
    pub fn apply(self, x: f32, y: f32) -> (f32, f32) {
        (
            self.a * x + self.c * y + self.tx,
            self.b * x + self.d * y + self.ty,
        )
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
}
