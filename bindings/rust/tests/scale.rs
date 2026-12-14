use tidal_kit::{Error, Result, Scale};

#[test]
fn bounded_axes_support_large_offsets_reversed_ranges_and_precise_log_values() -> Result<()> {
    let start = 1e18;
    let end = start + 512.;
    let time = Scale::linear((start, end), (100., 0.))?;
    assert_eq!(time.domain(), (start, end));
    assert_eq!(time.range(), (100., 0.));
    assert_eq!(time.project(start + 128.), Some(75.));
    assert_eq!(time.invert(75.), Some(start + 128.));
    assert_eq!(time.project(start - 128.), None);
    assert_eq!(time.invert(100.01), None);

    let log = Scale::log((end, start), (-1., 1.))?;
    assert_eq!(log.project(end), Some(-1.));
    assert_eq!(log.project(start), Some(1.));
    assert!((log.project(start + 128.).unwrap() - 0.5).abs() < 1e-14);
    assert_eq!(log.invert(0.5), Some(start + 128.));
    let adjacent = Scale::log((start, start + 128.), (1., 0.))?;
    assert_eq!(adjacent.invert(0.), Some(start + 128.));
    assert_eq!(adjacent.project(start), Some(1.));
    Ok(())
}

#[test]
fn rejects_singular_nonfinite_and_nonpositive_log_inputs() -> Result<()> {
    let normal = (1., 5.);
    let s = Scale::log(normal, (-1., 1.))?;
    for v in [f64::NAN, f64::INFINITY, f64::NEG_INFINITY] {
        assert!(Scale::linear((0., v), normal).is_err());
        assert!(Scale::log(normal, (v, 1.)).is_err());
        assert_eq!(s.project(v), None);
        assert_eq!(s.invert(v), None);
    }
    for domain in [(1., 1.), (1., 0.), (-1., 1.)] {
        assert!(matches!(
            Scale::log(domain, normal),
            Err(Error::InvalidScale)
        ));
    }
    assert!(Scale::linear(normal, (0., -0.)).is_err());
    assert!(Scale::linear((10., 10.), normal).is_err());
    Ok(())
}

#[test]
fn ticks_are_bounded_distinct_domain_values() -> Result<()> {
    let mut buf = [0.; Scale::MAX_TICKS + 1];
    let s = Scale::log((100., 1.), (0., 1.))?;
    assert!(s.ticks(&mut []).is_empty());
    assert_eq!(s.ticks(&mut buf[..1]), &[100.]);
    assert_eq!(s.ticks(&mut buf[..3]), &[100., 10., 1.]);
    assert_eq!(s.ticks(&mut buf[..7]), &[100., 50., 20., 10., 5., 2., 1.]);
    let fractional = Scale::linear((0., 0.6), (1., 0.))?;
    assert_eq!(fractional.ticks(&mut buf[..2]), &[0., 0.6]);
    assert_eq!(fractional.ticks(&mut buf[..4]), &[0., 0.2, 0.4, 0.6]);
    let wide = Scale::log((f64::from_bits(1), f64::MAX), (0., 99.))?;
    let ticks = wide.ticks(&mut buf);
    assert!((2..=Scale::MAX_TICKS).contains(&ticks.len()));
    assert!(ticks.windows(2).all(|p| p[0] < p[1]));
    assert!(ticks.iter().all(|&v| wide.project(v).is_some()));
    assert_eq!(buf[Scale::MAX_TICKS], 0.);
    Ok(())
}

#[test]
fn batches_preserve_gaps_indices_and_source_data() -> Result<()> {
    let s = Scale::log((1., 100.), (80., 0.))?;
    let input = [0., 1., f64::INFINITY, 10., f64::NAN, 100., 101.];
    let mut screen = [0.; 7];
    s.project_into(&input, &mut screen)?;
    assert!((screen[3] - 40.).abs() < 1e-12);
    let mut data = [0.; 7];
    s.invert_into(&screen, &mut data)?;
    let mut scratch = input;
    s.project_in_place(&mut scratch)?;
    for i in 0..input.len() {
        match s.project(input[i]) {
            None => assert!(screen[i].is_nan() && scratch[i].is_nan() && data[i].is_nan()),
            Some(v) => {
                assert_eq!(v, screen[i]);
                assert_eq!(v, scratch[i]);
                assert!((data[i] - input[i]).abs() < 1e-12);
            }
        }
    }
    scratch[0] = -1.;
    s.invert_in_place(&mut scratch)?;
    assert!(scratch[0].is_nan());
    assert_eq!(scratch[3], data[3]);
    assert_eq!(input[3], 10.);
    Ok(())
}

#[test]
fn batched_lengths_are_checked_before_writing() -> Result<()> {
    let s = Scale::linear((0., 1.), (0., 10.))?;
    s.project_into(&[], &mut [])?;
    s.invert_in_place(&mut [])?;
    let mut dst = [9.; 2];
    assert!(s.project_into(&[1.], &mut dst).is_err());
    assert!(s.invert_into(&[1.; 3], &mut dst).is_err());
    assert_eq!(dst, [9.; 2]);
    let mut batch = vec![1.; Scale::MAX_SAMPLES + 1];
    assert!(s.project_in_place(&mut batch).is_err());
    assert!(batch.iter().all(|&x| x == 1.));
    s.project_in_place(&mut batch[..Scale::MAX_SAMPLES])?;
    assert_eq!(batch[Scale::MAX_SAMPLES - 1], 10.);
    assert_eq!(batch[Scale::MAX_SAMPLES], 1.);
    Ok(())
}
