# frozen_string_literal: true

module Shellfie
  class CLI
    # Turns plain terminal output, such as `ls --color | shellfie generate - --text`, into a configuration.
    module TextInput
      PROMPT = '$ '
      MAX_COLUMNS = 160
      MIN_WIDTH = 300
      private_constant :PROMPT, :MAX_COLUMNS, :MIN_WIDTH

      module_function

      def parse(path, command: nil, theme: nil)
        content = read(path).force_encoding(Encoding::UTF_8).scrub.sub(/(?:\r?\n)+\z/, '')
        raise ConfigError, 'There is no text to render' if content.empty? && command.nil?

        lines = []
        lines << Line.new(prompt: PROMPT, command: command) if command
        lines << Line.new(output: content) unless content.empty?
        fit(theme: theme || Config::DEFAULTS[:theme], lines: lines)
      end

      def read(path)
        limit = Parser::MAX_INCLUDE_BYTES
        content = path == '-' ? $stdin.read(limit + 1).to_s : File.binread(path, limit + 1).to_s
        raise ConfigError, "Text is too large (max #{limit} bytes)" if content.bytesize > limit

        content.dup
      rescue Errno::ENOENT
        raise ConfigError, "Text file not found: #{path}"
      end

      # Makes the window as wide as the longest line, and wraps lines that are longer than MAX_COLUMNS.
      def fit(values)
        widest = build(values, MAX_COLUMNS)
        columns = Renderer.new(widest).layout(shadow: false)[:lines].map do |line|
          line[:segments].sum { |segment| Terminal::TextMetrics.cell_width(segment.text) }
        end.max.to_i
        build(values, columns)
      end

      def build(values, columns)
        font = Themes::Registry.resolve(Config.new(values)).font
        width = (columns * font[:size] * 0.6).ceil + 1 + (Config::DEFAULTS[:window][:padding] * 2)
        Config.new(**values, window: { width: [width, MIN_WIDTH].max, overflow: 'wrap' })
      end
      private_class_method :read, :fit, :build
    end
  end
end
