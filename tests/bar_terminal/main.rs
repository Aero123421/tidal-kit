use tidal_kit::{
    run, Action, App, Event, Hint, HintBarOptions, HintVariant, ImageProtocol, Key, Options,
    PixelSurface, Rect, Result, Style, Theme, Tidal,
};

struct Model {
    pixels: PixelSurface,
    state: char,
}

impl App for Model {
    fn image_protocol(&self) -> ImageProtocol {
        ImageProtocol::Kitty
    }

    fn event(&mut self, event: Event) -> Action {
        match event {
            Event::Key {
                key: Key::Character(c),
                ..
            } => {
                self.state = c;
                Action::Redraw
            }
            _ => Action::Ignore,
        }
    }

    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        ui.clear(0);
        let label = if self.state == 'u' { "保存" } else { "Save" };
        let items = [Hint::new("S", label), Hint::new("?", "Help")];
        let area = Rect::new(2, 1, ui.width() - 4, 1);
        let opts = HintBarOptions {
            variant: HintVariant::Segmented,
            primary: Some(0),
            trailing: Some(1),
            pressed: Some(1),
            ..Default::default()
        };
        let bar = ui.present_hint_bar(area, &items, opts, &mut self.pixels)?;
        assert_eq!(bar.shown, 2);
        assert_eq!(bar.background, Theme::default().selected);
        assert!(ui.snapshot()?.contains(label));
        if self.state == 'm' {
            ui.text(24, 1, "Menu", Style::new(0xffffff, 0))?;
        }
        Ok(())
    }
}

fn main() -> Result<()> {
    let mut model = Model {
        pixels: PixelSurface::new(1, 1)?,
        state: ' ',
    };
    run(&mut model, Options::default())
}
