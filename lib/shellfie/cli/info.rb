# frozen_string_literal: true

require 'json'
require 'cgi/escape'

module Shellfie
  class CLI
    module Info
      VALIDATION_FORMATS = %w[text json sarif junit].freeze
      SWATCH_COLORS = %i[foreground red green yellow blue magenta cyan].freeze

      private

      def run_init
        template = File.read(File.join(__dir__, 'templates', 'init.yml'))
        puts template.gsub('{{VERSION}}') { VERSION }
      end

      def run_themes
        puts 'Available themes:'
        puts
        Themes::Registry.available_themes.each { |theme| puts theme_line(theme, theme: theme) }
        puts
        puts 'Available color schemes:'
        Themes::Registry.available_color_schemes.each { |scheme| puts theme_line(scheme, color_scheme: scheme) }
        puts
        puts 'Use: shellfie generate config.yml -o output.png -t THEME_NAME'
      end

      # Terminals also show the colors on the background of the theme.
      def theme_line(name, **options)
        return "  #{name}" unless $stdout.tty? && !ENV.key?('NO_COLOR')

        colors = Themes::Registry.resolve(Config.new(**options)).colors
        rgb = ->(key) { colors[key].delete_prefix('#').scan(/../).first(3).map(&:hex).join(';') }
        swatches = SWATCH_COLORS.map { |key| "\e[38;2;#{rgb.call(key)}m███" }.join
        format('  %-17s', name) + "\e[48;2;#{rgb.call(:background)}m  #{swatches}  \e[0m"
      end

      def run_validate(options)
        validate_validation_format(options.format)
        # Without a file, the report says that one is required.
        results = (@args.empty? ? [nil] : @args).map { |path| validate_file(path) }
        options.format == 'text' ? print_validation(results) : puts(validation_report(options.format, results))
        error = results.filter_map { |result| result[:error] }.first
        exit exit_code_for(error) if error
      end

      def validate_file(path)
        raise ConfigError, 'Input file is required' unless path

        result = read_configuration_version(path) == 2 ? validate_session_config(path) : validate_render_config(path)
        result.merge(path: path)
      rescue Shellfie::Error => e
        { path: path, error: e }
      rescue SystemCallError => e
        { path: path, error: FileSystemError.new(e.message) }
      end

      def print_validation(results)
        results.each do |result|
          if result[:error]
            warn_error "Error: #{result[:error].message}"
          elsif results.one?
            puts result[:summary].call
          else
            puts "✓ #{result[:path]}"
          end
        end
      end

      def run_inspect(options)
        input_file = take_required_input_file
        if read_configuration_version(input_file) == 2
          inspect_session_config(input_file, json: options.json)
        else
          inspect_render_config(input_file, json: options.json)
        end
      end

      def take_required_input_file
        @args.shift || raise(ConfigError, 'Input file is required')
      end

      def validate_validation_format(format)
        return if VALIDATION_FORMATS.include?(format)

        raise ValidationError, 'validation format must be text, json, sarif, or junit'
      end

      def validate_session_config(input_file)
        session = Session::Config.parse(input_file)
        { details: { version: 2, steps: session.steps.size, outputs: session.outputs.size },
          summary: lambda {
            ['✓ Session configuration is valid', "  Steps: #{session.steps.size}", "  Outputs: #{session.outputs.size}"]
          } }
      end

      def validate_render_config(input_file)
        config = Parser.parse(input_file)
        warn_literal_escapes(config)
        mode = config.animated? ? 'animated' : 'static'
        { details: { version: 1, theme: config.theme, mode: mode }, summary: -> { render_summary(config, mode) } }
      end

      def render_summary(config, mode)
        lines = if config.animated?
                  ["  Source frames: #{config.frames.size}",
                   "  Estimated render frames: #{Animation::FrameBuilder.new(config).build.size}"]
                else
                  ["  Lines: #{config.lines.size}"]
                end
        geometry = Renderer.new(config).estimate
        ['✓ Configuration is valid', "  Theme: #{config.theme}", "  Title: #{config.title}", "  Mode: #{mode}", *lines,
         "  Estimated size: #{geometry[:canvas_width]}x#{geometry[:canvas_height]}",
         "  Logical size: #{geometry[:logical_width]}x#{geometry[:logical_height]} @#{geometry[:scale]}x"]
      end

      def inspect_session_config(input_file, json:)
        session = Session::Config.parse(input_file)
        info = {
          config: session.to_h,
          mode: session.mode,
          terminal: session.terminal,
          steps: session.steps.size,
          outputs: session.outputs
        }
        return puts(JSON.pretty_generate(info)) if json

        puts 'Session:'
        puts '  Version: 2'
        puts "  Mode: #{session.mode}"
        puts "  Terminal: #{session.terminal[:columns]}x#{session.terminal[:rows]} (#{session.terminal[:shell]})"
        puts "  Steps: #{session.steps.size}"
        puts "  Outputs: #{session.outputs.size}"
      end

      def inspect_render_config(input_file, json:)
        info = Shellfie.inspect_config(input_file)
        info[:unicode] = {
          version: Terminal::TextMetrics::UNICODE_VERSION,
          width_table: Terminal::TextMetrics::WIDTH_TABLE_VERSION,
          ambiguous_width: info.dig(:config, :window, :ambiguous_width) || 1
        }
        return puts(JSON.pretty_generate(info)) if json

        puts 'Config:'
        puts "  Version: #{info[:config][:version]}"
        puts "  Theme: #{info[:theme]}"
        puts "  Title: #{info[:config][:title]}"
        puts "  Mode: #{info[:config][:frames].empty? ? 'static' : 'animated'}"
        puts "  Lines: #{info[:config][:lines].size}"
        puts "  Frames: #{info[:config][:frames].size}"
        puts "  Estimated size: #{info[:geometry][:canvas_width]}x#{info[:geometry][:canvas_height]}"
        puts "  Logical size: #{info[:geometry][:logical_width]}x#{info[:geometry][:logical_height]} @#{info[:geometry][:scale]}x"
        puts "  Unicode: #{info[:unicode][:version]} (width table #{info[:unicode][:width_table]}, ambiguous=#{info[:unicode][:ambiguous_width]})"
        info.fetch(:fonts, {}).each do |style, font|
          fingerprint = font[:sha256] ? " (sha256: #{font[:sha256]})" : ''
          puts "  Font #{style}: #{font[:name] || 'not found'}#{fingerprint}"
        end
      end

      def run_doctor
        failed = false
        DependencyChecker.doctor.each do |check|
          status = check[:ok] ? 'ok' : 'fail'
          failed ||= !check[:ok]
          puts "#{status.ljust(4)} #{check[:name]}: #{check[:detail]}"
        end
        exit 4 if failed
      end

      def run_version
        puts "shellfie #{VERSION}"
      end

      def validation_report(format, results)
        case format
        when 'json' then json_validation_report(results)
        when 'sarif' then sarif_validation_report(results)
        when 'junit' then junit_validation_report(results)
        end
      end

      # Errors in included files have the location in those files.
      def error_details(result)
        message = result[:error].message
        file, line, column, text = message.match(/\A(.+?):(\d+):(\d+): (.*)\z/m)&.captures
        return { path: result[:path], message: message }.compact unless file && File.file?(file)

        path = File.identical?(file, result[:path]) ? result[:path] : file.delete_prefix("#{Dir.pwd}/")
        { path: path, line: line.to_i, column: column.to_i, message: text }
      end

      def json_validation_report(results)
        files = results.map do |result|
          { valid: !result[:error], path: result[:path], details: result[:details],
            errors: result[:error] ? [error_details(result).merge(message: result[:error].message)] : [] }
        end
        report = files.one? ? files.first : { valid: files.all? { |file| file[:valid] }, files: files }
        JSON.pretty_generate({ version: 1 }.merge(report))
      end

      def sarif_validation_report(results)
        failures = results.select { |result| result[:error] }.map do |result|
          details = error_details(result)
          region = { startLine: details[:line], startColumn: details[:column] } if details[:line]
          location = { physicalLocation: { artifactLocation: { uri: details[:path] }, region: region }.compact } if details[:path]
          { level: 'error', message: { text: details[:message] }, locations: [location].compact }
        end
        JSON.pretty_generate(
          version: '2.1.0', '$schema': 'https://json.schemastore.org/sarif-2.1.0.json',
          runs: [{ tool: { driver: { name: 'shellfie', version: VERSION } }, results: failures }]
        )
      end

      def junit_validation_report(results)
        cases = results.map do |result|
          message = CGI.escapeHTML(result[:error].message) if result[:error]
          failure = %(<failure message="#{message}">#{message}</failure>) if message
          %(<testcase name="#{CGI.escapeHTML(result[:path] || 'configuration')}">#{failure}</testcase>)
        end
        failures = results.count { |result| result[:error] }
        %(<testsuite name="shellfie validate" tests="#{results.size}" failures="#{failures}">#{cases.join}</testsuite>)
      end
    end
  end
end
