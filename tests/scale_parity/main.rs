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
    Ok(())
}
