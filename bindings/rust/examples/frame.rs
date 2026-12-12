//! Print one ANSI frame to stdout. Terminal lifecycle stays with the caller.
use std::io::{self, Write};
use tidal_kit::{Attrs, Batch, Rect, Style, Tidal};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut ui = Tidal::new(48, 6)?;
    let mint = Style::new(0x74edbc, 0x0b0e18);
    ui.panel(Rect::new(0, 0, 48, 6), mint);
    let mut batch = Batch::new();
    batch.text(3, 1, 42, "TIDAL  /  Rust", mint.with(Attrs::BOLD))?;
    batch.text(3, 2, 42, "進捗  72%", Style::default())?;
    batch.progress(3, 4, 42, 0.72, Style::new(mint.fg, 0x283147))?;
    ui.submit(&batch)?;
    let mut out = io::stdout().lock();
    ui.present(&mut out)?;
    out.flush()?;
    Ok(())
}
