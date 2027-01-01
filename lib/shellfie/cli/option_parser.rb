# frozen_string_literal: true

require 'optparse'

module Shellfie
  class CLI
    class OptionParser
      COMMANDS = {
        'generate' => 'Render outputs from a configuration file',
        'run' => 'Execute and render a version 2 terminal session',
        'record' => 'Run a session and save a cassette or editable YAML',
        'replay' => 'Render a cassette or asciinema recording without executing commands',
        'new' => 'Create a config from a template',
        'format' => 'Normalize YAML formatting',
        'compile' => 'Print the resolved config or session IR',
        'schema' => 'Print the version 1 or 2 JSON Schema',
        'completion' => 'Print bash, zsh, fish, or PowerShell completion',
        'watch' => 'Regenerate when a config or included file changes',
        'init' => 'Output sample configuration',
        'themes' => 'List available themes',
        'validate' => 'Validate configuration file',
        'inspect' => 'Print resolved config and estimated image size',
        'doctor' => 'Check dependencies and local environment',
        'version' => 'Show version',
        'help' => 'Show this help'
      }.freeze

      class << self
        def parse(command, args)
          options = Options.new
          parser = parser_for(command, options)
          # Without this, -h would stand for another option that starts with h, such as --head.
          parser&.on_tail('-h', '--help', 'Show this help') do
            puts parser
            exit
          end
          parser&.parse!(args)
          options.freeze
        end

        def switches(command)
          parser_for(command, Options.new)&.top&.list.to_a.grep(::OptionParser::Switch)
        end

        def help
          ::OptionParser.new do |parser|
            parser.banner = <<~HELP.chomp
              Shellfie - Deterministic terminal visual compiler

              Usage: shellfie <command> [options]
                     shf <command> [options]
            HELP
            parser.separator ''
            parser.separator 'Commands:'
            COMMANDS.each do |command, description|
              parser.separator format('  %-11s %s', command, description)
            end
            parser.separator ''
            parser.separator 'Generate Options:'
            generate_parser(Options.new).summarize.each { |line| parser.separator(line.chomp) }
            parser.separator ''
            parser.separator <<~EXAMPLES.chomp
              Examples:
                shellfie generate config.yml -o terminal.png
                shellfie generate config.yml -o demo.gif --animate
                shellfie generate config.yml -o retina.png --scale 2
                shellfie run -o listing.png -- ls -l
                shellfie generate build.log --text -o build.png
                shellfie init > my-config.yml
                shellfie themes

                # Short form
                shf generate config.yml -o terminal.png
                shf init > config.yml
            EXAMPLES
          end.to_s
        end

        private

        def parser_for(command, options)
          case command
          when 'generate', 'g' then generate_parser(options)
          when 'run' then session_parser(options, record: false)
          when 'record' then session_parser(options, record: true)
          when 'replay' then replay_parser(options)
          when 'new' then new_parser(options)
          when 'format' then format_parser(options)
          when 'compile' then compile_parser(options)
          when 'watch' then watch_parser(options)
          when 'validate' then validate_parser(options)
          when 'inspect' then inspect_parser(options)
          when 'schema' then ::OptionParser.new('Usage: shellfie schema [1|2]')
          when 'completion' then ::OptionParser.new('Usage: shellfie completion bash|zsh|fish|powershell')
          when 'init' then ::OptionParser.new('Usage: shellfie init > CONFIG.yml')
          when 'themes', 'doctor', 'version' then ::OptionParser.new("Usage: shellfie #{command}")
          end
        end

        def new_parser(options)
          options.template = 'static'
          ::OptionParser.new('Usage: shellfie new CONFIG.yml [options]') do |opts|
            opts.on('--template NAME', 'static, animation, run, tui, ci, or theme-gallery') do |name|
              options.template = name
            end
            opts.on('--force', 'Overwrite an existing file') { options.force = true }
          end
        end

        def format_parser(options)
          ::OptionParser.new('Usage: shellfie format CONFIG.yml... [options]') do |opts|
            opts.on('--check', 'Exit unsuccessfully if formatting differs') { options.check = true }
            opts.on('--force', 'Format even if comments are removed') { options.force = true }
          end
        end

        def compile_parser(options)
          options.format = 'json'
          ::OptionParser.new('Usage: shellfie compile CONFIG.yml [options]') do |opts|
            opts.on('--format FORMAT', 'json or yaml') { |value| options.format = value }
          end
        end

        def watch_parser(options)
          options.interval = 0.5
          generate_parser(options).tap do |opts|
            opts.banner = 'Usage: shellfie watch INPUT_FILE -o PATH [options]'
            opts.on('--interval SECONDS', Float, 'Polling interval') { |value| options.interval = value }
          end
        end

        def validate_parser(options)
          options.format = 'text'
          ::OptionParser.new('Usage: shellfie validate CONFIG.yml... [options]') do |opts|
            opts.on('--format FORMAT', 'text, json, sarif, or junit') { |value| options.format = value }
          end
        end

        def inspect_parser(options)
          ::OptionParser.new('Usage: shellfie inspect CONFIG.yml [options]') do |opts|
            opts.on('--json', 'Print machine-readable JSON') { options.json = true }
          end
        end

        def generate_parser(options)
          ::OptionParser.new do |opts|
            opts.banner = 'Usage: shellfie generate INPUT_FILE [options]'
            opts.on('-o', '--output PATH', 'Output path or {name}-{theme}-{scale}.{format} template; repeatable') do |path|
              options.output = [*options.output, path]
            end
            opts.on('--text', 'Read INPUT_FILE as terminal output instead of YAML') { options.text = true }
            opts.on('--command TEXT', 'Show a command above the output of --text') { |text| options.command = text }
            line_options(opts, options, '--text')
            appearance_options(opts, options)
            opts.on('-a', '--animate', 'Render animated output') { options.animate = true }
            opts.on('--preset NAME', 'readme, ogp, widescreen, standard, or vertical') do |name|
              unless Generate::ASPECT_PRESETS.key?(name)
                raise ValidationError,
                      "preset must be one of: #{Generate::ASPECT_PRESETS.keys.join(', ')}"
              end

              options.preset = name
            end
            opts.on('--typing-rate CPS', Integer, 'Typing rate in characters per second') do |value|
              options.typing_rate = parse_rate(value)
            end
            opts.on('--framerate FPS', Integer, 'Output timing precision in frames per second') do |value|
              options.framerate = parse_framerate(value)
            end
            opts.on('--fps FPS', Integer, 'Deprecated alias for --framerate') do |value|
              warn 'Warning: --fps is deprecated; use --framerate'
              options.framerate = parse_framerate(value)
            end
            opts.on('--seed N', Integer, 'Deterministic animation seed') { |value| options.seed = parse_seed(value) }
            opts.on('--overflow MODE', 'Line overflow mode (clip, wrap, scroll)') { |value| options.overflow = value }
            opts.on('--wrap', 'Wrap long lines') { options.wrap = true }
            opts.on('--no-wrap', 'Clip long lines') { options.wrap = false }
            opts.on('--exact-size', 'Make output canvas match the configured window size') { options.exact_size = true }
            opts.on('--format FORMAT',
                    'Output format (png, gif, svg, svg-raster, webp, apng, mp4, webm, ' \
                    'png-sequence, html, txt, ansi, json, asciicast)') do |value|
              options.format = parse_output_format(value)
            end
            opts.on('--force', 'Overwrite existing output files') { options.force = true }
            opts.on('--check', 'Fail if the existing output differs without replacing it') { options.check = true }
            opts.on('--jobs N', Integer, 'Render up to N inputs in parallel (1-32)') do |value|
              options.jobs = parse_jobs(value)
            end
            opts.on('--quiet', 'Suppress non-error output') { options.quiet = true }
            opts.on('--verbose', 'Print extra progress information') { options.verbose = true }
            opts.on('--manifest PATH', 'Write a reproducibility manifest') { |path| options.manifest = path }
          end
        end

        def session_parser(options, record:)
          ::OptionParser.new do |opts|
            opts.banner = "Usage: shellfie #{record ? 'record' : 'run'} SESSION.yml [options]"
            opts.banner += "\n       shellfie run -o PATH [options] -- COMMAND [ARGUMENTS]" unless record
            session_output_options(opts, options)
            line_options(opts, options, 'COMMAND') unless record
            size_options(opts, options) unless record
            pace_options(opts, options) unless record
            opts.on('--cassette PATH', 'Write an offline replay cassette') { |path| options.cassette = path }
            opts.on('--yaml PATH', 'Write an editable compose recording') { |path| options.yaml = path } if record
          end
        end

        def replay_parser(options)
          ::OptionParser.new do |opts|
            opts.banner = 'Usage: shellfie replay SESSION.json|RECORDING.cast [options]'
            session_output_options(opts, options)
            pace_options(opts, options)
            redact_option(opts, options, 'the recording')
            { from: 'Start', to: 'Stop' }.each do |name, verb|
              opts.on("--#{name} SECONDS", Float, "#{verb} at this time of the recording") do |value|
                raise ValidationError, "#{name} must not be negative" if value.negative?

                options[name] = value
              end
            end
          end
        end

        def pace_options(opts, options)
          opts.on('--framerate FPS', Integer, 'Show at most FPS frames in a second, which makes smaller files') do |value|
            options.framerate = parse_framerate(value)
          end
          opts.on('--idle-time-limit SECONDS', Float, 'Shorten pauses longer than SECONDS') do |value|
            raise ValidationError, 'idle time limit must be positive' unless value.positive?

            options.idle_time_limit = value
          end
        end

        def size_options(opts, options)
          opts.on('--columns N', Integer, 'Terminal width for COMMAND (default 100)') do |value|
            options.columns = parse_size(value, 'columns', 500)
          end
          opts.on('--rows N', Integer, 'Terminal height for COMMAND, where animations scroll (default 40)') do |value|
            options.rows = parse_size(value, 'rows', 200)
          end
        end

        def line_options(opts, options, source)
          opts.on('--prompt TEXT', "Prompt in front of the command, such as '❯ ' (default '$ ')") do |value|
            raise ValidationError, 'prompt must be a single line' if value.match?(/[\r\n]/)

            options.prompt = value
          end
          opts.on('--head N', Integer, "Keep the first N lines of the output of #{source}") do |value|
            options.head = parse_lines(value)
          end
          opts.on('--tail N', Integer, "Keep the last N lines of the output of #{source}") do |value|
            options.tail = parse_lines(value)
          end
          opts.on('--highlight LINES', "Highlight lines of the output of #{source}, such as 3,5-7 or /error/") do |value|
            options.highlight = value.start_with?('/') ? parse_pattern(value) : parse_line_ranges(value)
          end
          opts.on('--line-numbers', "Number the lines of the output of #{source}") { options.line_numbers = true }
          redact_option(opts, options, "the output of #{source}")
        end

        def redact_option(opts, options, source)
          opts.on('--redact TEXT', "Cover TEXT in #{source} with asterisks, such as my-name or /token=\\S+/; repeatable") do |value|
            raise ValidationError, 'redact must not be empty' if value.empty?

            pattern = value.match?(%r{\A/.+/i?\z}) ? parse_pattern(value, 'redact') : Regexp.new(Regexp.escape(Terminal::TextMetrics.utf8(value)))
            options.redact = [*options.redact, pattern]
          end
        end

        def appearance_options(opts, options)
          opts.on('--title TEXT', 'Override the window title') { |value| options.title = value }
          opts.on('-t', '--theme NAME', 'Override theme (macos, ubuntu, windows)') { |value| options.theme = value }
          opts.on('--color-scheme NAME', 'Override the color scheme (see shellfie themes)') do |value|
            options.color_scheme = value
          end
          opts.on('--dark-color-scheme NAME', 'Color scheme of SVG and HTML for viewers in dark mode') do |value|
            options.dark_color_scheme = value
          end
          opts.on('--font NAME', 'Override the font with an installed one, by name or path') { |value| options.font = value }
          opts.on('--font-size PIXELS', Integer, 'Override the font size') do |value|
            options.font_size = parse_size(value, 'font size', 200)
          end
          opts.on('-s', '--scale FACTOR', 'Output scale (1, 2, 3)') { |value| options.scale = parse_scale(value) }
          opts.on('-w', '--width PIXELS', Integer, 'Override width') { |value| options.width = value }
          opts.on('--margin PIXELS', Integer, 'Space around the window') { |value| options.margin = value }
          opts.on('--background COLORS', 'Color behind the window, or two for a gradient, such as ff7a18,5b2bd9') do |value|
            options.background = parse_background(value)
          end
          opts.on('--playback-speed FACTOR', Float, 'Playback speed multiplier') do |value|
            options.playback_speed = parse_playback_speed(value)
          end
          opts.on('--no-shadow', 'Disable shadow effect') { options.shadow = false }
          opts.on('--transparent', 'Transparent background') { options.transparent = true }
          opts.on('--no-header', 'Disable window header (headless mode)') { options.headless = true }
        end

        def session_output_options(parser, options)
          appearance_options(parser, options)
          parser.on('-o', '--output PATH', 'Output path (overrides config outputs); repeatable') do |path|
            options.output = [*options.output, path]
          end
          parser.on('--format FORMAT', 'Output format') { |value| options.format = parse_output_format(value) }
          parser.on('-a', '--animate', 'Render the captured timeline') { options.animate = true }
          parser.on('--force', 'Overwrite existing outputs') { options.force = true }
          parser.on('--quiet', 'Suppress generated paths') { options.quiet = true }
        end

        # Shells take an unquoted # for a comment, so colors work without it.
        def parse_background(value)
          colors = value.split(',', -1).map { |color| color[/\A#?(\h{6}|\h{3})\z/, 1] }
          return colors.values_at(0, -1).map { |color| "##{color}" } if colors.size.between?(1, 2) && colors.all?

          raise ValidationError, 'background must be one or two colors such as ff7a18,5b2bd9'
        end

        def parse_scale(value)
          scale = Integer(value, exception: false)
          return scale if [1, 2, 3].include?(scale)

          raise ValidationError, 'scale must be 1, 2, or 3'
        end

        def parse_rate(value)
          rate = Integer(value, exception: false)
          return rate if rate&.between?(1, 1_000)

          raise ValidationError, 'typing rate must be between 1 and 1000'
        end

        def parse_framerate(value)
          framerate = Integer(value, exception: false)
          return framerate if framerate&.between?(1, 120)

          raise ValidationError, 'framerate must be between 1 and 120'
        end

        def parse_playback_speed(value)
          speed = Float(value, exception: false)
          return speed if speed&.positive? && speed <= 100

          raise ValidationError, 'playback speed must be greater than 0 and at most 100'
        end

        def parse_seed(value)
          seed = Integer(value, exception: false)
          return seed if seed&.between?(0, 2_147_483_647)

          raise ValidationError, 'seed must be between 0 and 2147483647'
        end

        def parse_size(value, name, limit)
          return value if value.between?(1, limit)

          raise ValidationError, "#{name} must be between 1 and #{limit}"
        end

        def parse_lines(value)
          return value if value.positive?

          raise ValidationError, 'the number of lines must be positive'
        end

        def parse_line_ranges(value)
          value.split(',', -1).map do |part|
            first, last = part.strip.match(/\A(\d+)(?:-(\d+))?\z/)&.captures
            range = first.to_i..(last || first).to_i
            raise ValidationError, 'highlight must be line numbers, such as 3,5-7, or a pattern, such as /error/' unless range.begin.positive? && range.any?

            range
          end
        end

        def parse_pattern(value, name = 'highlight')
          pattern, ignore_case = Terminal::TextMetrics.utf8(value).match(%r{\A/(.+)/(i?)\z})&.captures
          raise ValidationError, "#{name} pattern must look like /error/ or /error/i" unless pattern

          Regexp.new(pattern, ignore_case == 'i')
        rescue RegexpError => e
          raise ValidationError, "#{name} pattern is invalid: #{e.message}"
        end

        def parse_jobs(value)
          jobs = Integer(value, exception: false)
          return jobs if jobs&.between?(1, 32)

          raise ValidationError, 'jobs must be between 1 and 32'
        end

        def parse_output_format(value)
          format = value.to_s.downcase
          return format if Generate::SUPPORTED_FORMATS.include?(format)

          raise ValidationError, "format must be one of: #{Generate::SUPPORTED_FORMATS.join(', ')}"
        end
      end
    end
  end
end
