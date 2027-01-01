# frozen_string_literal: true

require 'fileutils'
require_relative '../session/cassette'
require_relative '../output_writer'
require_relative '../session/config'

module Shellfie
  class CLI
    module Run
      private

      def run_session(options)
        option = %i[prompt head tail highlight line_numbers columns rows idle_time_limit framerate redact].find { |name| options[name] }
        raise ConfigError, "--#{option.to_s.tr('_', '-')} requires a command after --" if option

        capture_live_session(options, recording: false)
      end

      def run_program(options)
        raise ConfigError, 'A command is required after --' if @program.empty?
        raise ConfigError, "Unexpected argument before --: #{@args.first}" unless @args.empty?
        raise ConfigError, '--cassette requires a session file' if options.cassette

        resolved = resolve_session_outputs([], base_dir: Dir.pwd, options: options)
        preflight_session_artifacts(resolved, nil, nil, options: options)
        preflight_render_dependencies(resolved.map { |_path, format, _output| format })
        raise DependencyError, 'Live sessions are not supported on native Windows' if Gem.win_platform?

        still_only = %i[highlight line_numbers].find { |name| options[name] }
        if still_only && resolved.any? { |_path, format, output| output[:animate] || %w[asciicast cast].include?(format) }
          raise ConfigError, "--#{still_only.to_s.tr('_', '-')} requires a still image"
        end

        apply_overrides(Config.new, options)
        size = { columns: options.columns || Program::COLUMNS, rows: options.rows || Program::ROWS }
        events, status = Program.run(@program, **size, max_bytes: TextInput.max_bytes(options))
        warn "Command exited with status #{status.exitstatus || status.termsig}" unless status.success? || options.quiet
        command = Program.command_line(@program)
        redacting(options) do |redaction|
          events = redaction.events(events) if redaction
          command = redaction.apply([command]).first if redaction
        end
        resolved.each { |output| render_program_output(events, output, command: command, size: size, options: options) }
      end

      def render_program_output(events, resolved_output, command:, size:, options:)
        path, format, output = resolved_output
        animate = output[:animate]
        cast = %w[asciicast cast].include?(format)
        if (animate || cast) && !options.head && !options.tail
          recording = Program.recording(events, command: command, prompt: options.prompt, title: options.title,
                                                idle_limit: options.idle_time_limit, framerate: options.framerate, **size)
          return write_session_cast(recording, path, format, options) if cast

          config = TextInput.play(recording, command: command, prompt: options.prompt, theme: options.theme, font: font_overrides(options))
        else
          config = TextInput.config(events.map { |event| event[:text] }.join,
                                    columns: size[:columns], head: options.head, tail: options.tail, highlight: options.highlight,
                                    line_numbers: options.line_numbers, command: command, prompt: options.prompt,
                                    theme: options.theme, font: font_overrides(options), animate: animate)
        end
        write_rendered_output(apply_overrides(config, options), path, animate: animate, format: format, options: options)
      end

      def record_session(options)
        capture_live_session(options, recording: true)
      end

      def read_session(input)
        Session::Config.parse(input)
      rescue ParseError => e
        raise if File.exist?(input) || %w[.yml .yaml].include?(File.extname(input).downcase)

        raise ParseError, "#{e.message}; to run a command, use shellfie run -o PATH -- #{input}"
      end

      def capture_live_session(options, recording:)
        input = @args.shift
        raise ConfigError, 'Session configuration is required' unless input

        config = read_session(input)
        raise ConfigError,
              'mode: replay is not executable; use shellfie replay CASSETTE.json' if config.mode == 'replay'

        cassette_path = options.cassette
        yaml_path = options.yaml
        if recording && !cassette_path && !yaml_path
          raise ConfigError, 'record requires --cassette PATH or --yaml PATH'
        end

        resolved_outputs = resolve_session_outputs(
          config.outputs,
          base_dir: config.base_dir,
          options: options,
          allow_empty: recording && (cassette_path || yaml_path)
        )
        preflight_session_artifacts(resolved_outputs, cassette_path, yaml_path,
                                     options: options, input_path: config.path)
        preflight_render_dependencies(resolved_outputs.map { |_path, format, _output| format })
        raise DependencyError, 'Live sessions are not supported on native Windows' if Gem.win_platform?

        apply_overrides(Config.new(theme: config.theme), options)

        require_relative '../session/runner'
        session = Session::Runner.new(config).run
        write_cassette(cassette_path, session, options) if cassette_path
        write_recording(yaml_path, session, options) if yaml_path
        render_session_outputs(
          session,
          config.outputs,
          base_dir: config.base_dir,
          theme: config.theme,
          render: config.render,
          options: options,
          resolved: resolved_outputs
        )
      end

      def replay_session(options)
        input = @args.shift
        raise ConfigError, 'Cassette file is required' unless input

        resolved = resolve_session_outputs([], base_dir: Dir.pwd, options: options)
        still = resolved.none? { |_path, format, output| output[:animate] || %w[asciicast cast].include?(format) }
        session = redacting(options) do |redaction|
          Session::Cassette.read(input, idle_limit: options.idle_time_limit, framerate: options.framerate,
                                        from: options.from, to: options.to, still: still, redaction: redaction)
        end
        preflight_session_artifacts(resolved, nil, nil, options: options, input_path: input)
        render_session_outputs(session, [], base_dir: Dir.pwd, theme: options.theme || 'macos', render: {},
                                            options: options, resolved: resolved)
      end

      def render_session_outputs(session, configured_outputs, base_dir:, theme:, render:, options:, resolved: nil)
        resolved ||= resolve_session_outputs(configured_outputs, base_dir: base_dir, options: options)
        resolved.each do |output|
          render_session_output(session, output, theme: theme, render: render, options: options)
        end
      end

      def render_session_output(session, resolved_output, theme:, render:, options:)
        path, format, output = resolved_output
        ensure_output_writable(path, options)
        animate = output.fetch(:animate, options.animate || CLI::Generate::ANIMATED_FORMATS.include?(format))
        capture = output[:capture]
        return write_session_cast(session, path, format, options) if %w[asciicast cast].include?(format) && !capture

        captured_lines = capture && (session.captures[capture] || session.captures[capture.to_sym])
        raise ConfigError, "Unknown capture: #{capture}" if capture && !captured_lines

        # The window fits the columns of the terminal, so the recording needs to know the size.
        font = font_overrides(options)
        if font.any?
          font = Themes::Registry.font_with(font, theme: options.theme || theme, font: render[:font] || {})
          render = render.merge(font: font)
        end
        config = apply_overrides(
          session.render_config(theme: theme, options: render, animated: animate, lines: captured_lines), options
        )
        configured = output.slice(:scale, :shadow, :transparent)
        output_options = CLI::Options.new(**configured, **options.to_h.compact).freeze
        write_rendered_output(config, path, animate: animate, format: format, options: output_options)
      end

      def write_session_cast(session, path, format, options)
        $stdout.binmode if path == '-'
        OutputWriter.write(path, extension: format, io: path == '-' ? $stdout : nil) do |temporary_path|
          File.binwrite(temporary_path, session.asciicast(playback_speed: options.playback_speed))
        end
        warn "Generated: #{path}" unless path == '-' || options.quiet
      end

      def resolve_session_outputs(configured_outputs, base_dir:, options:, allow_empty: false)
        outputs = if options.output
                    options.output.map { |path| { path: path, format: options.format, animate: options.animate } }
                  else
                    configured_outputs
                  end
        raise ConfigError,
              'Output is required with -o or outputs in the session config' if outputs.empty? && !allow_empty

        resolved = outputs.map { |output| resolve_session_output(output, base_dir: base_dir, options: options) }
        duplicate = resolved.group_by(&:first).find { |_path, items| items.size > 1 }&.first
        raise ConfigError, "Multiple outputs resolve to the same path: #{duplicate}" if duplicate

        resolved
      end

      def resolve_session_output(output, base_dir:, options:)
        path = output[:path] == '-' ? '-' : File.expand_path(output[:path], base_dir)
        format = (output[:format] || options.format || File.extname(path).delete_prefix('.')).to_s.downcase
        unless CLI::Generate::SUPPORTED_FORMATS.include?(format)
          raise ValidationError, "format must be one of: #{CLI::Generate::SUPPORTED_FORMATS.join(', ')}"
        end

        animate = output[:animate].nil? ? inferred_session_animation?(format, options) : output[:animate]
        validate_output_mode(format, animate, options)
        raise ConfigError, 'Captured screens cannot be rendered as animations' if output[:capture] && animate

        [path, format, output.merge(animate: animate)]
      end

      def inferred_session_animation?(format, options)
        options.animate || CLI::Generate::ANIMATED_FORMATS.include?(format)
      end

      def preflight_session_artifacts(resolved_outputs, cassette_path, yaml_path, options:, input_path: nil)
        metadata = [cassette_path, yaml_path].compact
        raise ConfigError, 'Cassette and YAML outputs cannot be stdout' if metadata.include?('-')

        paths = resolved_outputs.filter_map { |path, _format, _output| path unless path == '-' } +
                metadata.map { |path| File.expand_path(path) }
        validate_artifact_path_collisions(paths)
        validate_sequence_artifacts(resolved_outputs, paths)
        validate_session_input_collision(paths, input_path)

        sequences = resolved_outputs.filter_map { |path, format, _output| path if format == 'png-sequence' }
        directory = (paths - sequences).find { |path| File.directory?(path) }
        raise FileSystemError, "Output path is a directory: #{directory}" if directory

        paths.each { |path| ensure_output_writable(path, options) }
        validate_session_transparency(resolved_outputs, options)
      end

      def validate_artifact_path_collisions(paths)
        collision = paths.group_by { |path| canonical_output_path(path) }.find { |_path, items| items.size > 1 }&.first
        raise ConfigError, "Session artifacts resolve to the same path: #{collision}" if collision
      end

      def validate_sequence_artifacts(resolved_outputs, paths)
        canonical_paths = paths.map { |path| canonical_output_path(path) }
        sequence_dirs = resolved_outputs.filter_map do |path, format, _output|
          canonical_output_path(path) if format == 'png-sequence'
        end
        nested = sequence_dirs.find do |directory|
          canonical_paths.any? do |path|
            path != directory && (path_within?(path, directory) || path_within?(directory, path))
          end
        end
        raise ConfigError, "Session artifact conflicts with a PNG sequence directory: #{nested}" if nested

        resolved_outputs.each do |path, format, _output|
          if format == 'png-sequence' && Dir.exist?(path) && !replaceable_png_sequence_directory?(path)
            raise FileSystemError, "Refusing to replace a non-Shellfie directory: #{path}"
          end
        end
      end

      def validate_session_input_collision(paths, input_path)
        return unless input_path && paths.any? { |path|
          canonical_output_path(path) == canonical_output_path(input_path)
        }

        raise ConfigError, "Session artifact conflicts with the session configuration: #{input_path}"
      end

      def validate_session_transparency(resolved_outputs, options)
        transparent_mp4 = resolved_outputs.any? do |_path, format, output|
          format == 'mp4' && (options.transparent || output[:transparent])
        end
        raise ConfigError, 'MP4 output does not support transparency' if transparent_mp4
      end

      def write_cassette(path, session, options)
        FileUtils.mkdir_p(File.dirname(path)) unless File.dirname(path) == '.'
        if File.exist?(path) && !options.force
          raise FileSystemError, "Cassette already exists: #{path} (use --force to overwrite)"
        end

        Session::Cassette.write(path, session)
        warn "Recorded: #{path}" unless options.quiet
      end

      def write_recording(path, session, options)
        FileUtils.mkdir_p(File.dirname(path)) unless File.dirname(path) == '.'
        if File.exist?(path) && !options.force
          raise FileSystemError, "Recording already exists: #{path} (use --force to overwrite)"
        end

        OutputWriter.write(path, extension: 'yml') do |temporary_path|
          File.write(temporary_path, YAML.dump(session.editable_config))
        end
        warn "Recorded: #{path}" unless options.quiet
      end
    end
  end
end
