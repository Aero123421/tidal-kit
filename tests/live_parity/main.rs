use std::io::{self, Write};
use tidal_kit::{
    Live,
    LiveMode::{Plain, Tty},
    Style, Tidal,
};

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let mut ui = Tidal::new(12, 3)?;
    let mut out = io::stdout().lock();
    let mut emit = |data: &[u8]| {
        out.write_all(data)?;
        out.write_all(&[0])
    };
    let style = Style::new(0x77ffcc, 0x101520);
    let log = Live::Log("✓\x1b[2J\n名");
    ui.text(0, 0, "海 e\u{301}", style)?;
    emit(ui.render_live(Live::Update, Tty)?)?;
    emit(ui.render_live(Live::Update, Tty)?)?;
    emit(ui.render_live(log, Tty)?)?;

    ui.text(1, 2, "15%", style)?;
    emit(ui.render_live(Live::Update, Plain)?)?;
    emit(ui.render_live(Live::Clear, Plain)?)?;
    emit(ui.render_live(log, Plain)?)?;
    emit(ui.render_live(Live::Finish, Plain)?)?;
    emit(ui.render_live(Live::Update, Tty)?)?;

    ui.resize(8, 1)?;
    ui.text(0, 0, "完了", style)?;
    emit(ui.render_live(Live::Update, Tty)?)?;
    emit(ui.render_live(Live::Clear, Tty)?)?;
    emit(ui.render_live(Live::Clear, Tty)?)?;
    emit(ui.render_live(Live::Finish, Tty)?)?;
    emit(ui.render_live(Live::Clear, Tty)?)?;
    Ok(())
}
