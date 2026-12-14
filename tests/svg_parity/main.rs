use std::io::{self, Write};
use tidal_kit::{Attrs, Mode, Style, SvgOptions, Tidal};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut ui = Tidal::new(10, 2)?;
    let mut out = io::stdout().lock();
    let style = Style::new(0x69e1e5, 0x111827);
    let attrs = Attrs::BOLD | Attrs::ITALIC | Attrs::UNDERLINE;
    ui.text(1, 0, "<&>e\u{301}海👩‍💻", style.with(attrs))?;
    ui.render()?;
    ui.text(1, 1, "██▌⢁", style)?;
    let dots = SvgOptions {
        vector_dots: true,
        ..Default::default()
    };
    write!(out, "{}\0", ui.snapshot_svg(SvgOptions::default())?)?;
    write!(out, "{}\0", ui.snapshot_svg(dots)?)?;
    out.write_all(ui.render()?)?;
    out.write_all(&[0])?;
    for mode in [Mode::Indexed, Mode::Mono] {
        ui.set_mode(mode)?;
        write!(out, "{}\0", ui.snapshot_svg(dots)?)?;
    }
    out.write_all(ui.render()?)?;
    out.write_all(&[0])?;
    Ok(())
}
