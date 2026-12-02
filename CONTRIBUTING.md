# Contributing to Dropsight

Thanks for helping! Bug reports, light scenes, translations and analysis improvements are all welcome.

## Before you start

- Build with `./build-app.sh` (Xcode 26+), run the tests with `swift test`. Both must pass before a pull request.
- `build-app.sh` signs with a stable local certificate kept in `.signing/`, so macOS keeps the app's permissions between builds. To distribute: `SIGN_IDENTITY="Developer ID Application: …" NOTARY_PROFILE=… ./build-app.sh` signs with a Developer ID and notarises.
- For a bigger change (a new output, a new analysis step), open an issue first so we can agree on the approach.
- Contributions written with AI tools are welcome, as the app itself was. You are responsible for what you submit: read it, test it, and try it on real lights when it changes what they do.

## How the code is organised

- **`Sources/ShowCore`** holds everything that can be tested without a Mac UI: the music analysis, the light engine, the outputs and the web server. New logic goes here, with a test in `Tests/ShowCoreTests`.
- **`Sources/Dropsight`** is the app: audio capture, the pipeline between capture and outputs, MIDI / OSC / hotkeys, menus, and the API the page calls. The same code builds the Linux server: Mac-only parts sit in `#if os(macOS)`, and `Platform.swift` stands in for what Linux lacks. Check a change there still builds on Linux (`docker build .`).
- **`Web`** is the control page. It holds no logic: it shows the state the app sends and sends commands back. Every decision stays in the app, so a phone shows exactly what the Mac shows.

## Conventions

- **Texts**: French is the source language. Write user-facing text in French, in Swift with `tr("…")` and in the page with `data-t` or `t("…")`, then add its translation to each of `Web/i18n-en.json`, `i18n-es.json`, `i18n-de.json` and `i18n-it.json`. A missing translation shows the French text.
- **Comments**: in English, and only for what the code can't say (why a threshold, what was measured).
- **Analysis changes**: say what you measured. `swift run -c release ShowEval <folder>` scores beats and drops on annotated tracks; a change that helps one track and hurts five isn't one.
- **Light safety**: any new flash or strobe goes through the show director's limits (`director.maxFlashHz`, `director.strobeAllowed`): at most 3 large flashes per second outside the Festival profile, no saturated red flashes.
- **Commits**: one change per commit, a summary line saying what changes for the user.
- **Never commit** `.signing/` (your local signing keys) or `build/`.

## Translations

To improve a translation, edit the matching `Web/i18n-xx.json` file: each line maps the French text to its translation. macOS permission texts are in `Resources/xx.lproj/InfoPlist.strings`.

## Licence

By contributing, you agree that your contribution is released under the project's licence, the GNU GPL v3.0 or later.
