# frozen_string_literal: true

require_relative '../config'
require_relative '../parser'
require_relative '../terminal/asciicast'
require_relative '../terminal/screen'

module Shellfie
  module Session
    class Recording
      attr_reader :events, :captures, :exit_status, :screen

      def initialize(columns:, rows:, title: 'Terminal Session', events: [], captures: {}, exit_status: nil)
        unless columns.is_a?(Integer) && columns.between?(1, 500) && rows.is_a?(Integer) && rows.between?(1, 200)
          raise ParseError, 'Invalid session dimensions'
        end

        @title = title
        @events = events
        @captures = captures
        @exit_status = exit_status
        @screen = Terminal::Screen.new(columns: columns, rows: rows)
        events.each { |event| @screen.feed(event[:text].to_s) if event.fetch(:visible, true) }
      end

      def record(text, delay: 0, visible: true, status: nil)
        screen.feed(text) if visible
        event = { text: visible ? text : '', delay: delay, visible: visible, status: status }
        events << event
        @exit_status = status unless status.nil?
        event
      end

      def capture(name)
        captures[name] = screen.render_lines
      end

      def render_config(theme:, options: {}, animated: false, lines: nil)
        font = options.fetch(:font, {})
        base = {
          theme: theme,
          title: @title,
          window: fit_columns(options.fetch(:window, {}), theme: theme, font: font),
          font: font,
          animation: options.fetch(:animation, {}),
          headless: options.fetch(:headless, false)
        }
        return animated_render_config(base, lines) if animated

        static_render_config(base, lines)
      end

      def editable_config
        frames = snapshots.map do |event, snapshot|
          {
            'screen' => snapshot,
            'delay' => [(event[:delay].to_f * 1_000).round, 1].max
          }
        end
        {
          'version' => 1,
          'title' => @title,
          'window' => { 'width' => fit_columns({}, theme: 'macos', font: {})[:width], 'visible_lines' => screen.rows },
          'frames' => frames
        }
      end

      def to_h
        {
          version: 1,
          title: @title,
          columns: screen.columns,
          rows: screen.rows,
          events: events,
          captures: captures,
          exit_status: exit_status
        }
      end

      def asciicast(playback_speed: nil)
        output = events.select { |event| event.fetch(:visible, true) }
                       .map { |event| event.merge(delay: event[:delay] / (playback_speed || 1).to_f) }
        Terminal::Asciicast.dump(columns: screen.columns, rows: screen.rows, title: @title, events: output)
      end

      private

      def fit_columns(window, theme:, font:)
        return window if window[:width]

        config = Shellfie::Config.new(theme: theme, font: font, window: window)
        content_width = (screen.columns * Themes::Registry.resolve(config).font[:size] * 0.6).ceil
        window.merge(width: [content_width + (config.window[:padding] * 2), config.window[:width]].max)
      end

      def animated_render_config(base, lines)
        raise ValidationError, 'Captured screens cannot be rendered as animations' if lines

        frames = snapshots.map do |event, snapshot|
          Frame.new(screen: snapshot, delay: [(event[:delay].to_f * 1_000).round, 1].max)
        end
        Shellfie::Config.new(**base, frames: frames)
      end

      def static_render_config(base, lines)
        rendered_lines = lines || screen.render_lines
        Shellfie::Config.new(**base, lines: rendered_lines.map { |line| Line.new(output: line) })
      end

      # Long sessions with much typing would exceed the limits, so they get fewer frames.
      def snapshots
        each_snapshot(events).to_a
      rescue ResourceLimitError
        visible = events.select { |event| event.fetch(:visible, true) }
        each_snapshot(Terminal::Asciicast.fit_frames(visible, screen.columns, screen.rows)).to_a
      end

      def each_snapshot(events)
        return to_enum(:each_snapshot, events) unless block_given?

        replay = Terminal::Screen.new(columns: screen.columns, rows: screen.rows)
        count = characters = 0
        events.each do |event|
          next unless event.fetch(:visible, true)

          text = event[:text].to_s
          next if text.empty? && !event[:delay].to_f.positive?

          count += 1
          if count > Shellfie::Config::DEFAULTS[:limits][:max_frames]
            raise ResourceLimitError, "Too many session frames (max #{Shellfie::Config::DEFAULTS[:limits][:max_frames]})"
          end

          replay.feed(text) unless text.empty?
          snapshot = event[:screen] || replay.render_lines
          characters += snapshot.sum(&:length)
          if characters > Shellfie::Config::DEFAULTS[:limits][:max_characters]
            raise ResourceLimitError,
                  "Session snapshots are too large (max #{Shellfie::Config::DEFAULTS[:limits][:max_characters]} characters)"
          end

          yield event, snapshot
        end
      end
    end
  end
end
