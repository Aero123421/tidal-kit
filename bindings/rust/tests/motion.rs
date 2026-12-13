use std::time::Duration;
use tidal_kit::{
    Action, App, Bezier, Error, Event, FrameInfo, MotionSample, Options, Result, TestScreen, Tidal,
    Transition,
};

fn close(a: f64, b: f64) {
    assert!((a - b).abs() < 1e-12, "{a} != {b}");
}

#[test]
fn bezier_uses_progress_as_time_and_permits_overshoot() -> Result<()> {
    close(Bezier::default().at(0.5)?, 0.802403387584857);
    close(Bezier::EASE_IN.at(0.5)?, 0.3153568125725393);
    close(Bezier::EASE_OUT.at(0.5)?, 0.6846431874274608);
    close(Bezier::EASE_IN_OUT.at(0.5)?, 0.5);
    // x(t) = t^3 and y(t) = 3t(1-t)+t^3, so t=1/2 at x=1/8.
    let custom = Bezier::new(0., 1., 0., 1.)?;
    close(custom.at(0.125)?, 0.875);
    let bounce = Bezier::new(0., 2., 1., 2.)?;
    assert!(bounce.at(0.5)? > 1.);
    assert_eq!(bounce.at(-1.)?, 0.);
    assert_eq!(bounce.at(2.)?, 1.);
    assert_eq!(bounce.at(f64::INFINITY), Err(Error::InvalidMotion));
    for (x, y) in [(-0.1, 0.), (1.1, 1.), (1., -65537.), (0., f64::NAN)] {
        assert_eq!(Bezier::new(x, 0., 1., y), Err(Error::InvalidMotion));
    }
    Ok(())
}

#[test]
fn retarget_is_continuous_and_settles_once() -> Result<()> {
    assert!(matches!(Transition::new(1e101), Err(Error::InvalidMotion)));
    let mut t = Transition::new(10.)?;
    assert!(!t.sample(0.)?.active);
    t.retarget_with_curve(1., 30., 4., Bezier::LINEAR)?;
    t.retarget_with_curve(2., 30., 4., Bezier::LINEAR)?;
    for (now, value, duration) in [(0., 1., -1.), (-1., 1., 1.), (1., 1e101, 0.)] {
        assert_eq!(t.retarget(now, value, duration), Err(Error::InvalidMotion));
    }
    assert_eq!(t.sample(f64::NAN), Err(Error::InvalidMotion));
    assert_eq!(
        t.sample(3.)?,
        MotionSample {
            value: 20.,
            active: true
        }
    );
    t.retarget(3., -5., 2.)?;
    assert_eq!(t.sample(3.)?.value, 20.);
    close(t.sample(4.)?.value, 20. - 25. * Bezier::EASE.at(0.5)?);
    let rest = MotionSample {
        value: -5.,
        active: false,
    };
    assert_eq!(t.sample(5.)?, rest);
    assert_eq!(t.sample(3.)?, rest);
    t.retarget(6., 12., 4.)?;
    let snapped = t.sample_with_preference(7., true)?;
    assert_eq!(
        snapped,
        MotionSample {
            value: 12.,
            active: false
        }
    );
    assert_eq!(t.sample(8.)?, snapped);
    t.retarget(9., 7., 0.)?;
    assert_eq!(
        t.sample(9.)?,
        MotionSample {
            value: 7.,
            active: false
        }
    );
    Ok(())
}

#[derive(Default)]
struct Probe {
    draws: Vec<FrameInfo>,
    ticks: usize,
    schedule: bool,
}
impl App for Probe {
    fn event(&mut self, _: Event) -> Action {
        Action::Redraw
    }
    fn wake(&mut self) -> Action {
        Action::Redraw
    }
    fn tick(&mut self) -> Action {
        self.ticks += 1;
        Action::Ignore
    }
    fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
        let frame = ui.frame_info().unwrap();
        self.draws.push(frame);
        if self.schedule {
            for fps in [1, 60, 10] {
                assert_eq!(
                    ui.request_frame(fps)?,
                    frame.focused && !frame.reduced_motion
                );
            }
            self.schedule = false;
        }
        for invalid in [0, 241] {
            assert_eq!(ui.request_frame(invalid), Err(Error::InvalidFrameRequest));
        }
        assert_eq!(ui.frame_info(), Some(frame));
        Ok(())
    }
}

#[test]
fn fastest_request_is_one_shot_and_independent_of_ticks() -> Result<()> {
    let mut ui = Tidal::new(10, 2)?;
    assert_eq!(ui.frame_info(), None);
    assert_eq!(ui.request_frame(1), Err(Error::InvalidFrameRequest));
    let mut app = Probe {
        schedule: true,
        ..Default::default()
    };
    let options = Options {
        tick_interval: Duration::from_millis(10),
        ..Default::default()
    };
    let mut screen = TestScreen::new(&mut app, 10, 2, options)?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.app().draws[0].seconds, 0.);
    assert_eq!(screen.step(Duration::from_nanos(16_666_666))?, None);
    assert_eq!(screen.app().ticks, 2);
    assert_eq!(screen.step(Duration::from_nanos(1))?, Some(0));
    close(screen.app().draws[1].seconds, 0.016666667);
    assert_eq!(screen.step(Duration::from_secs(1))?, None);
    assert_eq!(screen.app().ticks, 3);
    Ok(())
}

#[test]
fn earlier_redraw_replaces_request_and_focus_does_not_pause_clock() -> Result<()> {
    let mut app = Probe {
        schedule: true,
        ..Default::default()
    };
    let mut screen = TestScreen::new(&mut app, 10, 2, Options::default())?;
    screen.step(Duration::ZERO)?;
    screen.wake();
    screen.step(Duration::from_millis(5))?;
    assert_eq!(screen.step(Duration::from_secs(1))?, None);
    screen.dispatch(Event::Focus(false));
    screen.step(Duration::ZERO)?;
    assert!(!screen.app().draws.last().unwrap().focused);
    screen.dispatch(Event::Focus(true));
    screen.step(Duration::from_secs(2))?;
    close(screen.app().draws.last().unwrap().seconds, 3.005);
    assert_eq!(screen.app().ticks, 0);
    Ok(())
}

#[test]
fn reduced_and_unfocused_draws_suppress_requests() -> Result<()> {
    for reduced in [false, true] {
        let mut app = Probe {
            schedule: true,
            ..Default::default()
        };
        let mut screen = TestScreen::new(&mut app, 10, 2, Options::default())?;
        if reduced {
            screen.set_reduced_motion(true);
        } else {
            screen.dispatch(Event::Focus(false));
        }
        screen.step(Duration::ZERO)?;
        let info = screen.app().draws[0];
        assert_eq!((info.reduced_motion, info.focused), (reduced, reduced));
        let mut transition = Transition::new(0.)?;
        transition.retarget(0., 42., 1.)?;
        assert_eq!(transition.sample_frame(info)?.active, !reduced);
        assert_eq!(screen.step(Duration::from_secs(1))?, None);
    }
    Ok(())
}

#[test]
fn retained_surface_cannot_observe_later_frames() -> Result<()> {
    struct Swap(Option<Tidal>);
    impl App for Swap {
        fn event(&mut self, _: Event) -> Action {
            Action::Redraw
        }
        fn draw(&mut self, ui: &mut Tidal) -> Result<()> {
            assert!(ui.frame_info().is_some());
            if let Some(old) = &mut self.0 {
                assert_eq!(old.frame_info(), None);
                assert_eq!(old.request_frame(60), Err(Error::InvalidFrameRequest));
            } else {
                ui.request_frame(60)?;
                self.0 = Some(std::mem::replace(ui, Tidal::new(5, 1)?));
            }
            Ok(())
        }
    }
    let mut app = Swap(None);
    let mut screen = TestScreen::new(&mut app, 5, 1, Options::default())?;
    screen.step(Duration::ZERO)?;
    assert_eq!(screen.app().0.as_ref().unwrap().frame_info(), None);
    assert_eq!(screen.step(Duration::from_secs(1))?, None);
    screen.feed(b"x");
    assert!(screen.step(Duration::ZERO)?.is_some());
    Ok(())
}
