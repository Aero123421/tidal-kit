#![cfg(feature = "pixels")]

use std::f32::consts::FRAC_PI_2;
use tidal_kit::{
    Error,
    FillRule::{EvenOdd, NonZero},
    PathCommand as P, PixelError, PixelRect, PixelSurface, Result, Transform, VectorPath,
};

fn sample() -> Result<VectorPath> {
    // The command buffer need not survive compilation.
    let commands = [
        P::move_to(3., 3.),
        P::line_to(17., 3.),
        P::quadratic_to(23., 4., 19., 13.),
        P::cubic_to(17., 18., 2., 19., 3., 3.),
        P::close(),
        P::move_to(7., 7.),
        P::line_to(11., 7.),
        P::line_to(11., 10.),
        P::line_to(7., 10.),
        P::close(),
    ];
    VectorPath::with_tolerance(&commands, 0.125)
}

fn pixel(image: &PixelSurface, x: usize, y: usize) -> &[u8] {
    let offset = (y * image.width() as usize + x) * 3;
    &image.rgb()[offset..offset + 3]
}

#[test]
fn compiled_contours_reuse_geometry_across_surfaces_and_clips() -> Result<()> {
    let path = sample()?;
    let t = Transform::IDENTITY.scale(1.5, 1.25).translate(4., 2.);
    assert!(!path.contains(17., 12., t, EvenOdd)?);
    assert!(path.contains(17., 12., t, NonZero)?);
    assert!(path.contains_stroke(9., 6., t, 1.75)?);
    let mut image = PixelSurface::new(48, 32)?;
    let mut c = image.canvas();
    c.clear(0x172330)?;
    c.fill_path(&path, t, EvenOdd, 0x64ced3, 178)?;
    c.stroke_path(&path, t, 1.75, 0xffdf97, 211)?;
    let bg = [0x17, 0x23, 0x30];
    assert_eq!(pixel(&image, 17, 12), bg);
    assert_ne!(pixel(&image, 9, 6), bg);
    assert_ne!(pixel(&image, 12, 10), bg);
    image.resize(28, 16)?;
    image
        .canvas()
        .with_clip(PixelRect::new(16., 0., 12., 16.), |c| {
            c.fill_path(&path, t, NonZero, 0x112233, 255)
        })?;
    assert_eq!(pixel(&image, 17, 12), [0x11, 0x22, 0x33]);
    assert_eq!(pixel(&image, 12, 10), [0; 3]);
    assert!(path.contains(12., 10., t, NonZero)?);
    drop(image);
    let mut other = PixelSurface::new(16, 16)?;
    other
        .canvas()
        .fill_path(&path, Transform::default(), NonZero, 0xfeac10, 255)?;
    assert_eq!(pixel(&other, 9, 8), [0xfe, 0xac, 0x10]);
    Ok(())
}

#[test]
fn transform_order_and_constant_device_stroke_width() -> Result<()> {
    let id = Transform::default();
    assert_eq!(id, Transform::IDENTITY);
    let scale = id.scale(2., 3.);
    let shift = id.translate(5., -1.);
    assert_eq!(scale.then(shift).apply(3., 4.), (11., 11.));
    assert_eq!(shift.then(scale).apply(3., 4.), (16., 9.));
    let rotated = id.rotate(FRAC_PI_2).translate(10., 20.);
    let (x, y) = rotated.apply(3., 1.);
    assert!((x - 9.).abs() < 1e-5 && (y - 23.).abs() < 1e-5);

    let path = VectorPath::new(&[P::move_to(0., 0.), P::line_to(5., 0.), P::line_to(5., 5.)])?;
    assert!(path.contains(8., 23., rotated, EvenOdd)?);
    assert!(path.contains(7., 4., scale, EvenOdd)?);
    // The implicit closing edge contributes to the fill only.
    assert!(!path.contains_stroke(5., 7.5, scale, 2.)?);
    assert!(path.contains_stroke(-1., 0., scale, 2.)?);
    assert!(!path.contains_stroke(-1.1, 0., scale, 2.)?);
    assert!(path.contains_stroke(10.5, -0.5, scale, 2.)?);
    Ok(())
}

#[test]
fn rejects_bad_commands_and_complexity_before_drawing() {
    let start = P::move_to(1., 1.);
    let end = P::line_to(4., 1.);
    for commands in [
        &[][..],
        &[end],
        &[P::close()],
        &[start, P::close(), end],
        &[start, P::close(), P::close()],
        &[P::move_to(1_048_577., 0.)],
        &[start, P::quadratic_to(f32::NAN, 0., 1., 1.)],
        &[start; 1025],
    ] {
        assert!(matches!(
            VectorPath::new(commands),
            Err(Error::Pixels(PixelError::Path))
        ));
    }
    for tolerance in [0., 0.0009, 4097., f32::INFINITY, f32::NAN] {
        assert!(VectorPath::with_tolerance(&[start, end], tolerance).is_err());
    }
    assert!(VectorPath::with_tolerance(&[start; 1024], 0.001).is_ok());
    let mut crowded = [start; 1024];
    crowded[1023] = P::quadratic_to(0., 200., 400., 0.);
    assert!(VectorPath::new(&crowded).is_err());
}

#[test]
fn invalid_hits_are_errors_and_failed_draws_preserve_pixels() -> Result<()> {
    let path = sample()?;
    let mut image = PixelSurface::new(32, 32)?;
    let id = Transform::IDENTITY;
    let mut c = image.canvas();
    for width in [0., -1., 16385., f32::NAN] {
        assert!(path.contains_stroke(1., 1., id, width).is_err());
        assert!(c.stroke_path(&path, id, width, 0xffffff, 255).is_err());
    }
    for transform in [id.translate(f32::NAN, 1.), id.scale(1_000_000., 1.)] {
        assert!(path.contains(1., 1., transform, EvenOdd).is_err());
        assert!(c
            .fill_path(&path, transform, NonZero, 0xffffff, 255)
            .is_err());
    }
    assert!(path.contains(f32::INFINITY, 0., id, NonZero).is_err());
    assert!(path.contains_stroke(0., -1_048_577., id, 2.).is_err());
    assert!(c.fill_path(&path, id, NonZero, 0x1000000, 255).is_err());
    c.fill_path(&path, id, NonZero, 0xffffff, 0)?;
    assert!(image.rgb().iter().all(|b| *b == 0));
    assert!(path.contains(9., 8., id, NonZero)?);
    Ok(())
}
