use std::io::{self, IsTerminal, Write};
use tidal_kit::{pick_standalone, TerminalOptions};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let labels = ["開発", "検証", "本番"];
    let terminal = TerminalOptions {
        controlling_tty: !io::stdin().is_terminal() || !io::stdout().is_terminal(),
        ..TerminalOptions::default()
    };
    if let Some(i) = pick_standalone(&labels, terminal)? {
        writeln!(io::stdout().lock(), "{}", labels[i])?;
    }
    Ok(())
}
