# Create Tidal Kit

Start a JavaScript or TypeScript terminal app with Node.js 20+ and npm.

```sh
npm create tidal-kit@latest
```

Choose a new directory, a language and a starter. Press Enter to accept each default. The default JavaScript app lets you browse a file in hex and ASCII. Run these commands if you accepted the directory name.

```sh
cd my-app
npm test
npm start
```

Tests run headlessly. Use an interactive terminal for `npm start`. Press **?** for help in the viewer and **q** to quit. Edit `main.js` and run `npm run dev` to restart on changes.

## Skip prompts

Pass a destination and language. The first `--` forwards options to the initializer. In CI, set `npm_config_yes=true` to approve npm's own package installation prompt.

```sh
npm create tidal-kit@latest viewer -- --lang js
npm create tidal-kit@latest art -- --lang js --template pixels
npm create tidal-kit@latest picker -- --lang ts
```

| Language | Template | Example |
| --- | --- | --- |
| js | dashboard (default) | File viewer |
| js | pixels | Animated rings |
| js | agent | Screenshot review |
| js | session | Log replay |
| js | embed | Screenshot notes |
| ts | palette | Color picker |

TypeScript uses `main.mts`. Use Node 22.18+ with type stripping or provide TypeScript 5.5+ on PATH. The initializer accepts `--yes` to use defaults. Without a terminal, supply a destination or pass `--yes`. Existing directories are never overwritten.

## Offline use

npm needs registry access or cached packages for the initializer and its matching `tidal-kit` dependency. The initializer runs that package's `tidal new` command. It installs the bundled library from `vendor/tidal-kit` offline inside the new app, with lifecycle scripts disabled. Keep this directory when moving the project.

With the [full SDK](https://github.com/Aero123421/tidal-kit/releases), run `node bindings/js/cli.js new js viewer` from its root for the same starter without fetching the initializer.
