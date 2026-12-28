# frozen_string_literal: true

require 'fileutils'
require 'json'
require 'tempfile'
require 'yaml'

module Shellfie
  class CLI
    module Authoring
      TEMPLATE_NAMES = %w[static animation run tui ci theme-gallery].freeze

      private

      def run_new(options)
        path = @args.shift
        template = options.template
        raise ConfigError, 'Output path is required' unless path
        raise ValidationError, "unknown template: #{template}" unless TEMPLATE_NAMES.include?(template)
        if File.exist?(path) && !options.force
          raise FileSystemError,
                "File already exists: #{path} (use --force to overwrite)"
        end

        FileUtils.mkdir_p(File.dirname(path)) unless File.dirname(path) == '.'
        OutputWriter.write(path, extension: 'yml') do |temporary_path|
          File.write(temporary_path, File.read(File.join(__dir__, 'templates', "#{template}.yml")))
        end
        puts "Created: #{path}"
      end

      def run_format(options)
        path = @args.shift
        raise ConfigError, 'Configuration file is required' unless path

        original = YAMLSafety.read_file(path, max_bytes: Parser::MAX_INCLUDE_BYTES).force_encoding(Encoding::UTF_8)
        normalized = YAML.dump(
          YAMLSafety.load_file(path, max_bytes: Parser::MAX_INCLUDE_BYTES, symbolize_names: false)
        )
        return verify_format(path, original, normalized) if options.check
        return puts("Unchanged: #{path}") if original == normalized

        write_formatted(path, normalized)
        puts "Formatted: #{path}"
      end

      def verify_format(path, original, normalized)
        raise ValidationError, "Configuration is not formatted: #{path}" unless original == normalized

        puts "Formatted: #{path}"
      end

      def write_formatted(path, normalized)
        mode = File.stat(path).mode
        temp = Tempfile.new([File.basename(path), '.tmp'], File.dirname(path), binmode: true)
        temp.write(normalized)
        temp.close
        File.chmod(mode, temp.path)
        FileUtils.mv(temp.path, path)
      ensure
        temp&.close!
      end

      def run_compile(options)
        output_format = options.format
        path = @args.shift
        raise ConfigError, 'Configuration file is required' unless path
        raise ValidationError, 'compile format must be json or yaml' unless %w[json yaml].include?(output_format)

        version = read_configuration_version(path)
        value = version == 2 ? Session::Config.parse(path).to_h : Parser.parse(path).to_h
        puts(output_format == 'json' ? JSON.pretty_generate(value) : YAML.dump(value))
      end

      def run_schema
        version = Integer(@args.shift || 1, exception: false)
        raise ValidationError, 'schema version must be 1 or 2' unless [1, 2].include?(version)

        puts File.read(File.expand_path("../../../schema/shellfie-v#{version}.schema.json", __dir__))
      end

      def run_completion
        shell = @args.shift || 'bash'
        commands = CLI::OptionParser::COMMANDS.keys.join(' ')
        script = case shell
                 when 'bash' then "complete -W '#{commands}' shellfie shf"
                 when 'zsh' then "compdef '_arguments \"1:command:(#{commands})\"' shellfie shf"
                 when 'fish' then commands.split.map { |command| "complete -c shellfie -f -a #{command}" }.join("\n")
                 when 'powershell', 'pwsh'
                   <<~POWERSHELL.chomp
                     Register-ArgumentCompleter -Native -CommandName shellfie,shf -ScriptBlock {
                       param($wordToComplete)
                       '#{commands}'.Split(' ') | Where-Object { $_ -like "$wordToComplete*" }
                     }
                   POWERSHELL
                 else raise ValidationError, 'completion shell must be bash, zsh, fish, or powershell'
                 end
        puts script
      end

      def run_watch(options)
        input = @args.shift
        raise ConfigError, 'Input and -o output are required' unless input && options.output
        raise ValidationError, 'interval must be positive' unless options.interval.positive?

        watched = [File.realpath(input)]
        previous = nil
        loop do
          current = watch_snapshot(watched)
          if current != previous
            begin
              watched = regenerate(input, options.output)
            rescue SystemExit
              nil
            rescue Shellfie::Error => e
              warn_error "Error: #{e.message}"
            end
            previous = watch_snapshot(watched)
          end
          sleep options.interval
        end
      rescue Interrupt
        puts 'Stopped'
      end

      def regenerate(input, output)
        version = read_configuration_version(input)
        config = version == 2 ? Session::Config.parse(input) : Parser.parse(input)
        command = version == 2 ? 'run' : 'generate'
        CLI.new([command, input, '-o', output, '--force']).run
        config.source_paths
      end

      def watch_snapshot(paths)
        paths.to_h do |path|
          modified = File.mtime(path)
          [path, modified]
        rescue SystemCallError
          [path, nil]
        end
      end
    end
  end
end
