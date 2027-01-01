//! Runs the bridge without a window, for tests: commands come in on stdin and events go out on
//! stdout, one JSON object a line. The first line is the configuration.
use std::io::{BufRead, Write};
use tachyon_bridge::{App, Command, Config};

fn main() -> anyhow::Result<()> {
    let mut lines = std::io::stdin().lock().lines();
    let first = lines.next().ok_or_else(|| anyhow::anyhow!("no config"))??;
    let config: Config = serde_json::from_str(&first)?;
    let app = App::start(config, |event| {
        let mut out = std::io::stdout().lock();
        let _ = writeln!(out, "{}", serde_json::to_string(&event).unwrap());
        let _ = out.flush();
    })?;
    for line in lines {
        app.run(serde_json::from_str::<Command>(&line?)?);
    }
    app.stop();
    Ok(())
}
