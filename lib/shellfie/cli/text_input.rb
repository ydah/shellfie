# frozen_string_literal: true

require 'set'

module Shellfie
  class CLI
    # Turns plain terminal output, such as `ls --color | shellfie generate - --text`, into a configuration.
    module TextInput
      PROMPT = '$ '
      MAX_COLUMNS = 160
      MIN_WIDTH = 300
      # ponytail: the screen allocates every row at once; allocate rows lazily to lift this limit.
      MAX_ROWS = 50_000
      # Only a few lines of long logs are drawn with --head or --tail, so reading them is the only cost.
      MAX_CROPPED_BYTES = 32 * 1_048_576
      # Sequences that move the cursor to another line, erase other lines, insert, erase, or repeat characters,
      # move by tabs, set tab stops, or switch to line drawing characters.
      SCREEN_CONTROL = /\e(?:\[\??[\d;]*[@ABEFHIJLMSTXZ`bdfghrsu]|\[!p|[78DEHMc]|[()]0)/
      STYLE = /\e\[[\d;:]*m/
      private_constant :MAX_COLUMNS, :MIN_WIDTH, :MAX_ROWS, :MAX_CROPPED_BYTES, :SCREEN_CONTROL, :STYLE

      module_function

      def parse(path, redaction: nil, command: nil, **options)
        text = read(path, max_bytes(options))
        text = redaction.apply([text]).first if redaction
        command = redaction.apply([command]).first if redaction && command
        config(text, command: command, **options)
      end

      def max_bytes(options)
        options[:head] || options[:tail] ? MAX_CROPPED_BYTES : Parser::MAX_INCLUDE_BYTES
      end

      def size_hint(limit)
        "(max #{limit} bytes)#{'; shorten the output with --head or --tail' if limit < MAX_CROPPED_BYTES}"
      end

      def config(text, columns: MAX_COLUMNS, head: nil, tail: nil, highlight: nil, line_numbers: false,
                 command: nil, prompt: nil, theme: nil, font: {}, animate: false)
        raise ConfigError, '--highlight requires a still image' if highlight && animate
        raise ConfigError, '--line-numbers requires a still image' if line_numbers && animate

        content = redraw(Terminal::ANSINormalization.seven_bit(text).delete_prefix("\uFEFF"), columns).sub(/(?:\r?\n)+\z/, '')
        total = content.count("\n") + 1
        highlight = matching_lines(content, highlight) if highlight.is_a?(Regexp)
        content = crop(content, head.to_i, tail.to_i) if head || tail
        raise ConfigError, 'There is no text to render' if content.empty? && command.nil?

        content = number_lines(content, head.to_i, omitted_count(total, head, tail)) if line_numbers && !content.empty?

        lines = []
        lines << Line.new(prompt: prompt || PROMPT, command: command) if command
        if highlight
          numbers = visible_numbers(highlight, total, head, tail)
          raise ConfigError, '--head and --tail omit every line to highlight' if numbers.empty?

          lines.concat(highlight_lines(content, numbers.to_set))
        elsif !content.empty?
          lines << Line.new(output: content)
        end
        fitted = fit(appearance(theme, font).merge(lines: lines), columns)
        animate && command ? type_command(fitted) : fitted
      rescue ResourceLimitError => e
        raise ResourceLimitError, "#{e.message}; shorten the output with --head or --tail"
      end

      # Types the command, and then plays the recording in a window that fits every screen of it.
      def play(recording, command:, prompt: nil, theme: nil, font: {})
        theme ||= Config::DEFAULTS[:theme]
        screens = recording.render_config(theme: theme, animated: true).frames.map do |frame|
          Frame.new(screen: frame.screen.join("\n").rstrip.split("\n", -1), delay: frame.delay)
        end
        lines = [Line.new(output: screens.flat_map(&:screen).uniq.join("\n"))]
        fitted = fit(appearance(theme, font).merge(lines: lines), recording.screen.columns)
        Config.new(fitted.to_h.merge(lines: [], frames: [Frame.new(prompt: prompt || PROMPT, type: command), *screens]))
      end

      def appearance(theme, font)
        values = { theme: theme || Config::DEFAULTS[:theme] }
        font.empty? ? values : values.merge(font: Themes::Registry.font_with(font, **values))
      end

      def read(path, limit)
        content = path == '-' ? $stdin.read(limit + 1).to_s : File.binread(path, limit + 1).to_s
        raise ConfigError, "Text is too large #{size_hint(limit)}" if content.bytesize > limit

        content
      rescue Errno::ENOENT
        raise ConfigError, "Text file not found: #{path}"
      end

      # Programs that show progress go back to earlier lines, so what they leave on the screen counts.
      def redraw(content, columns)
        return content unless content.match?(SCREEN_CONTROL)

        rows = content.count("\n") + (content.size / columns) + Program::ROWS
        raise ConfigError, "Text that controls the screen is too long (max #{MAX_ROWS} lines)" if rows > MAX_ROWS

        screen = Terminal::Screen.new(columns: columns, rows: rows)
        screen.feed(content.gsub(/\r?\n/, "\r\n")).render_lines.join("\n")
      end

      # Keeps the first and last lines, and the colors that the omitted lines set.
      def crop(content, head, tail)
        lines = content.split("\n", -1)
        omitted = lines.size - head - tail
        return content unless omitted.positive?

        styles = last_styles(lines.first(head + omitted).join)
        noun = omitted == 1 ? 'line' : 'lines'
        last = lines.last(tail)
        last = ["\e[0m#{styles}#{last.first}", *last.drop(1)] unless last.empty?
        [*lines.first(head), "\e[0;2m... #{omitted} #{noun} omitted ...\e[0m", *last].join("\n")
      end

      def omitted_count(total, head, tail)
        head || tail ? [total - head.to_i - tail.to_i, 0].max : 0
      end

      # Applies tabs and carriage returns first, because they count from the start of the line without its number.
      def number_lines(content, head, omitted)
        styles = ''
        rows = content.split("\n", -1)
        digits = (rows.size + omitted).to_s.size
        rows.map.with_index(1) do |text, row|
          next text if omitted.positive? && row == head + 1

          number = omitted.positive? && row > head ? row + omitted - 1 : row
          line = "\e[0;2m#{number.to_s.rjust(digits)}\e[0m  #{styles}#{Terminal::ANSINormalization.normalize(text)}"
          styles = last_styles(styles + text)
          line
        end.join("\n")
      end

      def matching_lines(content, pattern)
        numbers = content.split("\n", -1).each.with_index(1).filter_map do |line, number|
          number..number if Terminal::ANSINormalization.normalize(line).gsub(STYLE, '').match?(pattern)
        end
        numbers.empty? ? raise(ConfigError, "No line matches #{pattern.inspect}") : numbers
      end

      # Returns where the lines of the whole output are after `crop`, which puts one line in place of the omitted ones.
      def visible_numbers(ranges, total, head, tail)
        missing = ranges.map(&:end).max
        raise ConfigError, "Line #{missing} cannot be highlighted because the output has #{total} line#{'s' if total > 1}" if missing > total

        omitted = omitted_count(total, head, tail)
        ranges.flat_map(&:to_a).filter_map do |number|
          next number if omitted.zero? || number <= head.to_i

          number - omitted + 1 if number > head.to_i + omitted
        end
      end

      def highlight_lines(content, numbers)
        styles = ''
        rows = content.split("\n", -1).each.with_index(1)
        rows.chunk_while { |(_, left), (_, right)| numbers.include?(left) == numbers.include?(right) }.map do |group|
          text = group.map(&:first).join("\n")
          line = Line.new(output: "#{styles}#{text}", selected: numbers.include?(group.first.last))
          styles = last_styles(styles + text)
          line
        end
      end

      # Only the last use of a sequence matters, and all of them could exceed the limit on characters.
      def last_styles(text)
        text.scan(STYLE).reverse.uniq.reverse.join
      end

      def type_command(config)
        frames = config.lines.map do |line|
          line.command ? Frame.new(prompt: line.prompt, type: line.command) : Frame.new(output: line.output)
        end
        Config.new(config.to_h.merge(lines: [], frames: frames))
      end

      # Makes the window as wide as the longest line, and wraps lines that are longer than the terminal and MAX_COLUMNS.
      def fit(values, columns)
        widest = build(values, [columns, MAX_COLUMNS].max)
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
      private_class_method :appearance, :read, :redraw, :crop, :omitted_count, :number_lines, :visible_numbers,
                           :matching_lines, :highlight_lines, :last_styles, :type_command, :fit, :build
    end
  end
end
