use tidal_kit::Scale;

fn row(values: &[f64]) {
    for (i, v) in values.iter().enumerate() {
        if i != 0 {
            print!(",");
        }
        print!("{:.0}", if v.is_nan() { -1. } else { *v });
    }
    print!("\0");
}

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let x = Scale::linear((1750000000., 1750000100.), (0., 600.))?;
    let y = Scale::log((1., 10000.), (80., 0.))?;
    row(&[
        x.project(1750000001.).unwrap(),
        x.project(1750000010.).unwrap(),
        x.invert(60.).unwrap(),
    ]);
    let mut data = [0., 1., 10., 100., 1000., 10000., 10001., f64::NAN];
    y.project_in_place(&mut data)?;
    row(&data);
    y.invert_in_place(&mut data)?;
    row(&data);
    row(Scale::log((100., 1.), (0., 100.))?.ticks(&mut [0.; 7]));
    let time = Scale::linear((1., 5.), (8., 0.))?;
    let xs = [0., 1., 1., 1., 1., 1., 1., 1., 2., 3., 4., 5., 5., 6.];
    let ys = [
        2.,
        100.,
        1000.,
        10.,
        100.,
        0.,
        1.,
        10.,
        1.,
        1e5,
        100.,
        f64::NAN,
        1.,
        3.,
    ];
    row(&[
        time.nearest(&xs, 7.)?.unwrap() as f64,
        time.nearest(&xs, 4.)?.unwrap() as f64,
        time.nearest(&xs, 0.)?.unwrap() as f64,
    ]);
    let mut values = vec![];
    for p in time.points(&y, &xs, &ys)? {
        values.extend([p.index() as f64, p.x, p.y, p.move_to() as u8 as f64]);
    }
    row(&values);
    Ok(())
}
