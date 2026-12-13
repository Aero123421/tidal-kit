fn main() -> tidal_kit::Result<()> {
    let labels = ["開発", "検証", "本番"];
    if let Some(i) = tidal_kit::pick(&labels)? {
        println!("{}", labels[i]);
    }
    Ok(())
}
