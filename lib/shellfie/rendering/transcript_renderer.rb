# frozen_string_literal: true

require 'json'
require_relative '../animation/frame_builder'
require_relative '../animation/timeline'
require_relative '../terminal/ansi_parser'
require_relative '../terminal/asciicast'
require_relative '../terminal/text_metrics'
require_relative '../output_writer'

module Shellfie
  module Rendering
    class TranscriptRenderer
      def initialize(config)
        @config = config
      end

      def render(output_path, format:, io: nil)
        OutputWriter.write(output_path, extension: format, io: io) do |temporary_path|
          value = case format
                  when 'json' then JSON.pretty_generate(document)
                  when 'ansi' then ansi_text
                  when 'asciicast', 'cast' then asciicast
                  else text
                  end
          File.binwrite(temporary_path, value)
        end
      end

      private

      attr_reader :config

      def final_lines
        return config.lines if config.frames.empty?

        Animation::FrameBuilder.new(config).build.last[:lines]
      end

      def text
        final_lines.flat_map do |line|
          command = "#{line.prompt}#{line.command}" if line.prompt || line.command
          [command, line.output].compact.map { |value| plain_text(value) }
        end.join("\n") + "\n"
      end

      def ansi_text
        ansi_lines(final_lines).join("\n") + "\n"
      end

      def ansi_lines(lines)
        lines.flat_map do |line|
          command = "#{line.prompt}#{line.command}" if line.prompt || line.command
          [command, line.output].compact
        end
      end

      def asciicast
        speed = config.animation[:playback_speed]
        events = asciicast_events.map { |event| event.merge(delay: event[:delay] / 1_000.0 / speed) }
        Terminal::Asciicast.dump(columns: columns, rows: rows, title: config.title, events: events)
      end

      def columns
        content_width = config.window[:width] - (config.window[:padding] * 2)
        [(content_width / (Themes::Registry.resolve(config).font[:size] * 0.6)).floor, 1].max
      end

      def rows
        config.window[:visible_lines] || text.lines.size
      end

      # Breaks lines before each new line instead of after it, so the last one does not scroll the screen.
      def asciicast_events
        events = ansi_lines(config.lines).map { |line| { text: line, delay: 0, new_line: true } }
        unless config.frames.empty?
          events += Animation::Timeline.new(config).each.flat_map { |event| timeline_events(event.kind, event.frame) }
          events << { text: '', delay: config.animation[:final_delay] }
        end
        first = events.index { |event| event[:new_line] || !event[:text].empty? }
        events.each_with_index.map do |event, index|
          line_break = "\n" if event[:new_line] && index > first
          { text: "#{line_break}#{event[:text]}".gsub(/\r?\n/, "\r\n"), delay: event[:delay] }
        end
      end

      def timeline_events(kind, frame)
        case kind
        when :screen then [{ text: "\e[0m\e[H\e[2J#{frame.screen.join("\n")}", delay: frame.delay }]
        when :command then typing_events(frame)
        when :output then output_events(frame)
        else [{ text: '', delay: frame.delay }]
        end
      end

      def typing_events(frame)
        speed = config.animation[:typing_speed]
        pause = frame.output.nil? && frame.delay.positive? ? frame.delay : config.animation[:command_delay]
        [{ text: frame.prompt.to_s, delay: speed, new_line: true }] +
          Terminal::TextMetrics.graphemes(frame.type).map { |text| { text: text, delay: speed } } +
          [{ text: '', delay: pause }]
      end

      def output_events(frame)
        lines = frame.output.to_s.split("\n", -1).map do |line|
          { text: line, delay: config.animation[:output_delay], new_line: true }
        end
        lines + [{ text: '', delay: frame.delay }]
      end

      def document
        {
          version: 1,
          title: config.title,
          lines: final_lines.map { |line| plain_value(line.to_h) },
          events: config.frames.map { |frame| plain_value(frame.to_h) }
        }
      end

      def plain_value(value)
        case value
        when String then plain_text(value)
        when Array then value.map { |item| plain_value(item) }
        when Hash then value.transform_values { |item| plain_value(item) }
        else value
        end
      end

      def plain_text(value)
        value.to_s.split("\n", -1).map do |line|
          Terminal::ANSIParser.new(state_mode: :line).parse(line).map(&:text).join
        end.join("\n")
      end
    end
  end
end
