//! Pipe UTF-8 lines in and print the selected line. With `--multi`, Tab
//! toggles rows and Enter prints all checked lines in input order.
use std::io::{self, IsTerminal, Read, Write};
use tidal_kit::{pick_many_standalone, pick_standalone, TerminalOptions};

fn choose() -> Result<(), Box<dyn std::error::Error>> {
    const MAX: usize = 256 * 1024;
    let mut args = std::env::args_os().skip(1);
    let usage = "usage: choose [--multi] < lines.txt";
    let multi = match (args.next(), args.next()) {
        (Some(flag), None) if flag == "--help" || flag == "-h" => {
            let help =
                "--multi  Tab checks a row, Ctrl+T toggles matches, Enter prints in input order.
         F3 reviews checks. F2 removes or restores a row. Esc returns to search.";
            writeln!(io::stdout().lock(), "{usage}\n{help}")?;
            return Ok(());
        }
        (None, None) => false,
        (Some(flag), None) if flag == "--multi" => true,
        _ => return Err(usage.into()),
    };
    let stdin = io::stdin();
    if stdin.is_terminal() {
        return Err("pipe or redirect UTF-8 lines into choose".into());
    }
    let mut input = String::new();
    stdin.take((MAX + 1) as u64).read_to_string(&mut input)?;
    if input.is_empty() || input.len() > MAX {
        return Err("expected 1 byte to 256 KiB of input".into());
    }

    let mut labels = Vec::new();
    for label in input.lines() {
        if labels.len() == 4096 {
            return Err("too many labels (maximum 4096)".into());
        }
        // Keep stdout safe to print, even if it goes directly to a terminal.
        if label.is_empty() || label.len() > 4096 || label.chars().any(char::is_control) {
            return Err("expected 1–4096 bytes per label without control characters".into());
        }
        labels.push(label);
    }

    let terminal = TerminalOptions {
        controlling_tty: true,
        inline_rows: if cfg!(windows) { 0 } else { 6 },
    };
    if multi {
        if let Some(indices) = pick_many_standalone(&labels, terminal)? {
            let mut out = io::stdout().lock();
            for i in indices {
                writeln!(out, "{}", labels[i])?;
            }
        }
    } else if let Some(i) = pick_standalone(&labels, terminal)? {
        writeln!(io::stdout().lock(), "{}", labels[i])?;
    }
    Ok(())
}

fn main() {
    if let Err(error) = choose() {
        eprintln!("choose: {error}");
        std::process::exit(1);
    }
}
