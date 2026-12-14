#![cfg(feature = "pixels")]

use std::f32::consts::FRAC_PI_2;
use tidal_kit::{
    Error,
    FillRule::{EvenOdd, NonZero},
    PathBounds, PathCommand as P, PathNearest, PixelError, PixelRect, PixelSurface, Result,
    Transform, VectorPath,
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
        assert!(path.stroke_bounds(id, width).is_err());
        assert!(path.contains_stroke(1., 1., id, width).is_err());
        assert!(c.stroke_path(&path, id, width, 0xffffff, 255).is_err());
    }
    for transform in [id.translate(f32::NAN, 1.), id.scale(1_000_000., 1.)] {
        assert!(path.bounds(transform).is_err());
        assert!(path.nearest(0., 0., transform).is_err());
        assert!(path.contains(1., 1., transform, EvenOdd).is_err());
        assert!(c
            .fill_path(&path, transform, NonZero, 0xffffff, 255)
            .is_err());
    }
    assert!(path.contains(f32::INFINITY, 0., id, NonZero).is_err());
    assert!(path.contains_stroke(0., -1_048_577., id, 2.).is_err());
    assert!(path.nearest(0., f32::NAN, id).is_err());
    assert!(path.nearest(1_048_577., 0., id).is_err());
    assert!(c.fill_path(&path, id, NonZero, 0x1000000, 255).is_err());
    c.fill_path(&path, id, NonZero, 0xffffff, 0)?;
    assert!(image.rgb().iter().all(|b| *b == 0));
    assert!(path.contains(9., 8., id, NonZero)?);
    Ok(())
}

#[test]
fn checked_transform_round_trip_and_limits() -> Result<()> {
    let id = Transform::IDENTITY;
    let pose = id.scale(-2., 4.).translate(16., -12.);
    assert_eq!(pose.try_apply(5., 2.)?, (6., -4.));
    assert_eq!(pose.apply_vector(5., 2.)?, (-10., 8.));
    let local = pose.inverse()?;
    assert_eq!(local.try_apply(6., -4.)?, (5., 2.));
    assert_eq!(local.apply_vector(-10., 8.)?, (5., 2.));
    assert_eq!(local.inverse()?, pose);

    let limit = 1_048_576.;
    let large = id.scale(limit, 1.);
    assert_eq!(large.try_apply(1., 0.)?, (limit, 0.));
    assert_eq!(large.inverse()?.apply_vector(limit, 0.)?, (1., 0.));
    assert!(large.apply_vector(2., 0.).is_err());
    assert!(large.try_apply(-2., 0.).is_err());
    assert!(id.try_apply(0., f32::INFINITY).is_err());
    assert!(id.apply_vector(limit + 1., 0.).is_err());
    for bad in [id.translate(limit + 1., 0.), id.translate(0., f32::NAN)] {
        assert!(bad.try_apply(0., 0.).is_err());
        assert!(bad.apply_vector(0., 0.).is_err());
        assert!(bad.inverse().is_err());
    }
    assert!(id.scale(0.0000001, 1.).inverse().is_err());
    assert!(matches!(
        id.scale(1., 0.).inverse(),
        Err(Error::Pixels(PixelError::Path))
    ));
    Ok(())
}

#[test]
fn snapping_uses_device_geometry_and_flattened_segment_order() -> Result<()> {
    let pose = Transform::IDENTITY.scale(2., 1.).translate(1., 2.);
    let commands = [
        P::move_to(0., 0.),
        P::line_to(2., 0.),
        P::line_to(2., 2.),
        P::close(),
        P::move_to(0., 6.),
        P::line_to(2., 6.),
    ];
    let open = VectorPath::new(&commands[..3])?;
    let b = open.bounds(pose)?.unwrap();
    assert_eq!(
        b,
        PathBounds {
            min_x: 1.,
            min_y: 2.,
            max_x: 5.,
            max_y: 4.
        }
    );
    let stroke = open.stroke_bounds(pose, 1.5)?.unwrap();
    assert!(stroke.contains(0.25, 4.75));
    assert!(!stroke.contains(0.24, 4.75));
    assert!(!open.contains_stroke(0.25, 4.75, pose, 1.5)?);
    assert_eq!(
        open.nearest(3., 3., pose)?,
        Some(PathNearest {
            x: 3.,
            y: 2.,
            distance: 1.,
            t: 0.5,
            segment: 0,
        })
    );
    assert_eq!(open.nearest(5., 2., pose)?.unwrap().segment, 0);
    let closed = VectorPath::new(&commands)?;
    let diagonal = closed.nearest(2., 3., pose)?.unwrap();
    assert_eq!(diagonal.segment, 2);
    assert!((diagonal.t - 0.7).abs() < 1e-14);
    assert!((diagonal.distance - 0.2_f64.sqrt()).abs() < 1e-14);
    // Two equally close edges on different contours. The first wins.
    assert_eq!(closed.nearest(5., 6., pose)?.unwrap().segment, 1);
    assert_eq!(closed.nearest(3., 8., pose)?.unwrap().segment, 3);
    Ok(())
}

#[test]
fn empty_and_collapsed_paths_are_distinct() -> Result<()> {
    let id = Transform::IDENTITY;
    let moves = VectorPath::new(&[P::move_to(1., 1.), P::move_to(2., 2.)])?;
    assert_eq!(moves.bounds(id)?, None);
    assert_eq!(moves.stroke_bounds(id, 2.)?, None);
    assert_eq!(moves.nearest(0., 0., id)?, None);
    assert!(moves.stroke_bounds(id, -0.).is_err());
    let dot = id.scale(0., 0.).translate(3., 4.);
    let path = sample()?;
    assert_eq!(
        path.nearest(0., 0., dot)?,
        Some(PathNearest {
            x: 3.,
            y: 4.,
            distance: 5.,
            t: 0.,
            segment: 0,
        })
    );
    assert!(path.bounds(dot)?.unwrap().contains(3., 4.));
    Ok(())
}

#[test]
fn elliptical_arcs_preserve_winding_and_device_queries() -> Result<()> {
    use std::f32::consts::TAU;
    let ring = VectorPath::new(&[
        P::arc(0., 0., 10., 6., 0., TAU),
        P::close(),
        P::arc(0., 0., 4., 2., 0., -TAU),
        P::close(),
    ])?;
    let m = Transform::IDENTITY.translate(20., 12.);
    assert_eq!(
        ring.bounds(m)?,
        Some(PathBounds {
            min_x: 10.,
            min_y: 6.,
            max_x: 30.,
            max_y: 18.
        })
    );
    assert!(!ring.contains(20., 12., m, NonZero)?);
    assert!(ring.contains(27., 12., m, NonZero)?);
    let h = ring.nearest(32., 12., m)?.unwrap();
    assert_eq!((h.x, h.y, h.distance), (30., 12., 2.));
    let quarter = VectorPath::new(&[P::arc(20., 12., 10., 6., 0., FRAC_PI_2)])?;
    assert!(quarter.contains_stroke(20., 18., Transform::IDENTITY, 1.)?);
    let line = VectorPath::new(&[P::move_to(0., 0.), P::arc(2., 0., 2., 1., 0., 0.)])?;
    assert_eq!(
        line.bounds(Transform::IDENTITY)?,
        Some(PathBounds {
            min_x: 0.,
            min_y: 0.,
            max_x: 4.,
            max_y: 0.
        })
    );
    for invalid in [
        P::arc(0., 0., 0., 1., 0., 1.),
        P::arc(0., 0., 1., -1., 0., 1.),
        P::arc(0., 0., 1., 1., f32::NAN, 1.),
        P::arc(0., 0., 1., 1., 0., -7.),
        P::arc(1_048_576., 0., 1., 1., 0., 1.),
    ] {
        assert!(matches!(
            VectorPath::new(&[invalid]),
            Err(Error::Pixels(PixelError::Path))
        ));
    }
    Ok(())
}
