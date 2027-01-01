# Changelog

## Unreleased

### Added

- Add `generate --text`, which renders the output of any command or a log file without a configuration, with `--command` to show the command above it.
- Add `shellfie run -o PATH -- COMMAND`, which runs a command in a terminal and renders its output in color. Animations play the output with its original timing, `--idle-time-limit` shortens long waits, and `--columns` and `--rows` set the size of the terminal.
- Add `--head` and `--tail` to `generate --text` and `run --` to shorten long output of up to 32 MB.
- Add `--highlight` to `generate --text` and `run --` to mark lines of the output by number or by a pattern such as `/error/i`.
- Add `--line-numbers` to `generate --text` and `run --`.
- Add `--redact` to `generate --text`, `run --`, and `replay` to cover names, paths, or tokens by text or by a pattern.
- Add `--prompt` to `generate --text` and `run --` to replace the `$ ` in front of the command.
- Show the colors of every theme and color scheme in `themes` when it writes to a terminal.
- Add `--title`, `--font`, and `--font-size` to `generate`, `run`, `record`, and `replay`.
- Add `--margin` and `--background` to the same commands to put a color or gradient behind the window.
- Find installed fonts by names such as `JetBrains Mono` in `font.family`, also on macOS, and warn when a font is not found instead of silently using another one.
- Draw icons and other rare characters with fonts from the font folders of macOS, such as a Nerd Font, and warn about characters that no font has.
- Accept `-o` several times to save one result in several formats; only the last one was written before.
- Add animated SVG and HTML output that needs neither ImageMagick nor ffmpeg and honors reduced-motion preferences.
- Add CJK text and color emoji, including flags, keycaps, skin tones, and joined emoji, to raster output by choosing fonts by glyph coverage.
- Add `nord`, `gruvbox_dark`, `tokyo_night`, `rose_pine`, `solarized_light`, `github_light`, `catppuccin_latte`, and `gruvbox_light` color schemes and `generate --color-scheme`.
- Add `--dark-color-scheme`, which makes SVG and HTML files that change their colors for viewers in dark mode.
- Add appearance options such as `--color-scheme`, `--scale`, `--width`, `--no-shadow`, and `--no-header` to `run`, `record`, and `replay`, and accept `generate` options in `watch`.
- Render asciinema v1, v2, and v3 recordings with `replay`, and shorten long pauses with `--idle-time-limit`.
- Add `--framerate` to `replay` and `run --`, which makes smaller files with fewer frames.
- Add `replay --from` and `--to` to render a part of a recording, or its screen at a given time.
- Complete options and values such as themes, color schemes, and formats, not only command names, in bash, zsh, fish, and PowerShell.
- Add DEC line drawing, absolute rows, character erase, scrolling, repeat, back-tab, tab stops, autowrap and origin modes, and full and soft reset to terminal emulation, and keep safe OSC 8 links from sessions.
- Warn about color codes such as `\e[32m` that YAML keeps as text, because they are not in double quotes.

### Changed

- Load the YAML parser and MiniMagick only when they are needed, which takes about 40% less time for small SVG, HTML, and text output of `--text` and for commands such as `version`.
- Keep pauses of more than 655 seconds in GIFs.
- Draw recordings of terminals that change their size at the size of each moment, instead of the largest one.
- Draw SF Mono, the font of the macOS theme, in its regular weight instead of a light one in raster output on macOS.
- Draw bold text in raster output with the bold font of the family, such as `JetBrainsMono-Bold.ttf`, instead of thickening the regular one.
- Read recordings of full-screen programs with about 40% less CPU time.
- Render still images of recordings up to twice as fast by drawing only the last screen.
- Draw several animation frames in one ImageMagick run, which takes about half the time for long animations.
- Keep animation frames as plain pixels while they fit in 512 MB of temporary files, and choose GIF colors from fewer pixels, which roughly halves the CPU time of animations.
- Draw neighbouring Japanese and other fallback characters together, which makes long text in those scripts several times faster to render.
- Draw long images in fewer ImageMagick runs, which takes about a fifth less CPU time for hundreds of colored lines.
- Render animation frames in parallel, blur wide shadows at reduced resolution, and build GIF palettes without dithering.
- Store only the changed part of each GIF frame, and read each frame once, which makes long GIFs several times faster to build and smaller.
- Merge fewer similar colors in GIFs, which makes them closer to the frames and often smaller.
- Choose GIF colors several times faster and with much less memory when the output scrolls.
- Make long and large GIF and WebP files within the default ImageMagick limits of Linux distributions, and explain the error when an image is larger than they allow.
- Encode long GIF and WebP files in parts on several cores, which takes a fraction of the time and memory.
- Show arguments such as `--color=always` without quotes in the command of `run --`.
- Write PNG files with 8 instead of 16 bits per color, which makes them two to six times smaller and looks the same.
- Draw tables and progress bars with fewer shapes, which is faster and makes SVG files smaller.
- Write smaller SVG files for graphs made of braille characters, tables, and progress bars, especially after compression.
- Write each APNG frame once with its exact delay instead of repeating it at the frame rate, which is faster.
- Encode lossless animated WebP with less effort by default, which is faster and makes files slightly larger. Set `animation.webp_method: 4` for the earlier behavior.
- Encode WebM on several cores, which takes less than half the time at the same size and quality.
- Measure emoji by emoji presentation and supplementary ideographs as two cells; the width table version is now 2.
- Widen session windows to fit every terminal column unless `render.window.width` is set.
- Position raster and SVG text on the terminal cell grid and draw bold and italic text in raster output.

### Fixed

- Show the prompt before every visible command of a session, without blank lines or internal commands in between, also in narrow terminals. Text goldens of sessions may need an update.
- Show the text of `type` steps in recordings of sessions as it is typed instead of all at once, and use fewer frames for long sessions instead of failing.
- Redact text of sessions also when its style changes in between or several steps print it.
- Keep SVG files valid when the text contains characters that XML forbids.
- Remove the other half of a wide character that a widened emoji covers.
- Use the bright colors of `one_dark`, `solarized_dark`, and `catppuccin_mocha` instead of the ones of the window theme.
- Remove the thin line between neighbouring selected lines in raster output.
- Say how to shorten output that is too long, and that animated formats need `--animate`.
- Say when `--text`, `replay`, or `--` is needed to render the given input.
- List the available names when a color scheme or window theme is unknown, and suggest a command when one is misspelled.
- Print only `Interrupted` when Ctrl-C stops an animation, instead of errors from the threads that draw it.
- Apply sequences that insert, erase, or repeat characters in `generate --text` and `run --`, and drop a byte order mark.
- Support insert mode in terminal emulation, and keep the screen when a program clears only the lines that scrolled off it.
- Fix `Argument list too long` errors for images with a few hundred lines of Japanese or other text outside the primary font.
- Draw box and block characters to the edges of their cells, so that tables and progress bars have no gaps.
- Draw dashed and diagonal lines and braille characters without gaps too, and without a font that has them.
- Draw the arrows of Powerline prompts without a patched font.
- Reset colors for sequences with empty fields, such as `ESC [ ; 1 m`, which kept the earlier color.
- Show boxes that programs draw with the line drawing character set in `run --`, `generate --text`, and `output`.
- Fix ImageMagick timeouts for tall or high-scale images and long animations.
- Fix lost indentation, vertically shifted text, and expanded `%` and backslash sequences in raster output.
- Fix charset, keypad, and private control sequences leaking into output as text.
- Apply 8-bit control characters such as U+009B instead of drawing them and the rest of their sequence as text.
- Wrap text that continues a full line after a program leaves the alternate screen instead of overwriting the last character.
- Stop `doctor` from failing when ImageMagick lacks SVG support, which rendering never uses.
- Stop `format` from silently deleting YAML comments; `--force` drops them.
- Fix a crash when writing asciicasts from `frames`, type their commands with the configured timing, and break lines so that players start them in the first column. Sessions now export their recorded timeline.
- Keep line breaks of multi-line `output` in TXT and JSON output.
- Give generated files and PNG sequence directories normal permissions instead of owner-only ones.
- Keep `selected` lines highlighted in animations.
- Fix commands echoed twice in sessions when the shell starts slowly.
- Fix wide characters erased when inserting cells in front of them.
- Write SVG, HTML, and formatted configuration files with LF line endings on Windows, so `format --check` passes after `format`.
- Fix `format --check` always failing for configuration files with non-ASCII text.
- Fix dropped gaps and styled trailing blanks in session screens, indexed underline colors applied as backgrounds, and a crash when wide characters overlap.
- Report empty configuration, session, cassette, and golden files, empty standard input, includes that are not mappings, and mistyped sections as errors instead of crashing.
- Reject oversized `repeat` combinations before copying their steps.
- Draw blank rows of session screens and lines with an empty `output` in images instead of dropping them.
- Fix raster output failing for text with dotted or dashed underlines, and draw colored underlines without a trace of the text color.
- Keep colors in headless images with a white or black background while they scroll.
- Align the window buttons of the `ubuntu` theme in SVG and HTML with raster output, and shorten long titles there too.
- Show curly, double, dotted, and dashed underlines and underline colors in SVG and HTML, which browsers ignored.
- Draw text with a monospace font on Windows for every theme, so that it stays on the cell grid at every font size.
- Keep the bottom padding of windows with many lines, whose last lines ran over the border.
- Draw family emoji as families instead of one person with Apple Color Emoji.
- Draw curly underlines as waves in raster output, and keep underlines connected in SVG when the viewer lacks the font.
- Remove the black line at the right or bottom edge of MP4 and WebM videos with an odd size.
- Fix transparent GIFs, which lost the window and showed text of earlier frames.
- Keep commands without a prompt in animations, and render animations whose delays are all zero as one frame.
- Render again when a file changes while `watch` is rendering.
- Report an error when a `run` or `record` output is an existing directory, instead of reporting success.
- Report unknown `validate --format` values without a backtrace.
- Show the usage of `init`, `themes`, `doctor`, `schema`, `completion`, and `version` with `--help` instead of running them, and the usage of any command with `help COMMAND`.
- List the formats that can be used when an output format is not supported.
- Check every file given to `validate` and `format` instead of ignoring all but the first.
- Say which file and line have a YAML syntax error.
- Keep up to ten times as many frames of colorful recordings and full-screen programs, which looked jerky.
- Render recordings and animations longer than 67 seconds as GIF, WebP, APNG, and PNG sequences, and videos of up to 11 minutes.
- Reject repeated keys and further documents in a YAML file, which were ignored and which `format` deleted.
- Say which value needs quotes when YAML reads it as a date, time, or symbol.
- Add the line and column of errors to the JSON and SARIF reports of `validate`, so that code scanning can show them in place.
- Report NUL characters in paths, font names, commands, and environment variables without a backtrace.
- Fix GIFs of output that scrolls for about half a minute or longer, which exceeded the default limits of ImageMagick on Debian and Ubuntu.
- Report arguments that a command does not use instead of ignoring them.
- Reject one output file such as `-o out.svg` for several inputs instead of creating a directory with that name.
- Fix a possible deadlock on Ruby 3.0 when several threads start rendering, as `generate --jobs` does.
- Keep fractions of a millisecond when `animation.playback_speed` is a whole number.

### Security

- Stop raster output from embedding the contents of a local file when a line starts with `@` followed by its path.
- Bound memory used by oversized cursor and editing control parameters.
- Apply `include_policy: root` declared by an included configuration to the files that it includes.

## 1.1.0 - 2026-08-29

### Added

- Add executable version 2 sessions with `run`, `record`, and `replay`; PTY sessions support command and key input, waits, assertions, hidden steps, redaction, named captures, editable recordings, and offline cassettes.
- Add native selectable-text SVG, accessible HTML, MP4, WebM, event-duration PNG sequences, plain and ANSI-preserving text, structured JSON, and asciinema v2 output. Legacy raster-backed SVG remains available as `svg-raster`.
- Add multiple configured outputs and capture-specific outputs from one session.
- Add JSON Schemas, file/line/column diagnostics, typo suggestions, and `new`, `format`, `compile`, `schema`, `completion`, and include-aware `watch` authoring commands.
- Add typed session variables, reusable and repeated step sets, and OS, shell, Ruby, and configured-environment step conditions.
- Add inferred output names, collision-checked output templates, common aspect presets, bounded parallel batch rendering with `--jobs`, and non-mutating output verification with `generate --check`.
- Add reproducibility manifests and JSON, SARIF, and JUnit validation reports for CI and editor integrations.
- Add a reusable GitHub Action for generating or checking outputs and Docker packaging for a consistent rendering environment.
- Add deterministic animation seeds, separate typing rate, frame timing, and playback speed controls, reverse and ping-pong playback, loop offsets, and format-specific GIF, WebP, and APNG controls.
- Add configurable East Asian Ambiguous width and report the active Unicode and width-table profile through inspection and manifests.
- Add broader terminal behavior for cursor movement, erase and insertion controls, alternate screens, scroll regions, colon-form colors, extended underline styles and colors, blink, conceal, and safe OSC 8 links.

### Changed

- Treat every frame `delay` as a post-action delay; a `type` frame's delay now overrides the global command delay, and `lines` initialize the screen when `frames` are also present.
- Treat an explicit WebP format as static unless the input has frames or `--animate` is supplied.
- Deprecate `--fps` in favor of `--framerate`; use `--typing-rate` to control input speed independently.

### Fixed

- Correct terminal tab stops, backspace behavior, wide-cell overwrites, grapheme-cluster typing, split Unicode input, line feeds, autowrap, and scroll-region editing.
- Correct animation duration rounding, duplicate-frame timing, APNG tail duration, playback-speed timing, and minimum video duration.
- Prevent output collisions before rendering, stream stdout without an output-sized memory copy, preserve existing outputs on failure, and remove partial animation files after errors or interruption.
- Improve live-session prompt and exit synchronization, preserve asynchronous output, honor PTY dimensions and working directories, and terminate leftover child processes.
- Improve `doctor` and dependency checks with real rendering, format delegates, fonts, security policy, and temporary-storage diagnostics.

### Security and reliability

- Add include cycle and chain diagnostics, per-file and aggregate size limits, and an optional symlink-aware root policy for includes and session working directories.
- Add environment allowlists, total and per-step timeouts, bounded regular-expression evaluation, output and control-sequence limits, and rendering workload and temporary-disk budgets.
- Add opt-in rejection of unsupported terminal graphics and an explicit policy for preserving only bounded `http`, `https`, and `mailto` OSC 8 links.

## 1.0.0 - 2026-05-20

### Added

- Add static SVG and WebP output plus animated WebP and APNG output, with format selection by extension or `--format` and binary output through stdout.
- Add batch generation from multiple files and glob patterns, directory outputs, automatic output-directory creation, and `--quiet` and `--verbose` modes.
- Add `inspect` for resolved configuration and output dimensions, and `doctor` for Ruby, ImageMagick, output-directory, and encoding checks.
- Add custom themes, Dracula, One Dark, Solarized Dark, and Catppuccin Mocha color schemes, configurable colors and window decorations, background gradients, font fallbacks, and block, bar, or underline cursors.
- Add reusable YAML includes, line selection and semantic prompt, command, and output colors.
- Add clip, wrap, and scroll overflow modes, exact-size and trimmed canvases, maximum height and line controls, configurable tab width, and per-line or persistent ANSI state.
- Add animation typing jitter and chunking, output and final delays, frame limits, global, adaptive, or theme palettes, optional dithering, and configurable scroll easing.
- Add public Ruby APIs for parsing, validating, rendering, and inspecting configurations.

### Changed

- Correct xterm 256-color values and malformed extended colors, and add dim, reverse, strikethrough, and overline styles plus carriage return, backspace, cursor movement, erase, and tab handling.
- Improve line measurement, clipping, wrapping, fixed-height scrolling, trailing-line preservation, stable animation dimensions, and Windows, Ubuntu, macOS, and headless window rendering.
- Refuse to replace an existing output unless `--force` is supplied, write outputs atomically, report errors on stderr, and distinguish filesystem failures with their own exit code.
- Reject unknown keys, invalid types, unsupported values, excessive lines, frames, characters, pixels, and rendered frames with clearer validation errors before rendering.

## 0.1.1 - 2026-01-12

- Change GIF disposal method from "background" to "none" for improved image handling.

## 0.1.0 - 2026-01-12

- Initial release.
