use std::io::{self, Write};
use tidal_kit::{pick_standalone, TerminalOptions};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let labels = ["開発", "検証", "本番"];
    if let Some(i) = pick_standalone(&labels, TerminalOptions::default())? {
        writeln!(io::stdout().lock(), "{}", labels[i])?;
    }
    Ok(())
}
