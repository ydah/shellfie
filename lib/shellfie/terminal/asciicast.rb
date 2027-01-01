# frozen_string_literal: true

require 'json'
require_relative '../config'
require_relative '../errors'
require_relative 'redaction'
require_relative 'screen'

module Shellfie
  module Terminal
    # Reads asciinema v1, v2, and v3 and writes v2. Events are { text:, delay: } with the delay in seconds after the text.
    module Asciicast
      MAX_FRAMES = 450
      MIN_FRAME_SECONDS = 1.0 / 30

      module_function

      def dump(columns:, rows:, title:, events:)
        header = { version: 2, width: columns, height: rows, title: title, env: { 'TERM' => 'xterm-256color' } }
        elapsed = 0.0
        lines = events.flat_map do |event|
          time = elapsed.round(6)
          elapsed += event[:delay]
          output = event[:text].split(Screen::SIZE).each_with_index.map { |part, index| [time, index.odd? ? 'r' : 'o', part] }
          output = output.reject { |_time, kind, part| kind == 'o' && part.empty? }
          output.empty? ? [[time, 'o', '']] : output
        end
        lines << [elapsed.round(6), 'o', ''] if events.any? && events.last[:delay].positive?
        [header, *lines].map { |line| "#{JSON.generate(line)}\n" }.join
      end

      def recording?(content)
        return true if version1(content)

        header = JSON.parse(content.each_line.first.to_s)
        header.is_a?(Hash) && [2, 3].include?(header['version'])
      rescue JSON::ParserError
        false
      end

      # Still images only need the last screen, so `still` joins the whole output.
      def parse(content, idle_limit: nil, framerate: nil, from: nil, to: nil, still: false, redaction: nil)
        header, *records = version1(content) || parse_lines(content)
        raise TypeError, 'events must be arrays' unless records.all?(Array)

        relative = header['version'] == 3
        size = relative ? header.fetch('term').values_at('cols', 'rows') : header.values_at('width', 'height')
        columns, rows = largest_size(size, records)
        raise ArgumentError, 'invalid terminal size' unless columns.between?(1, 500) && rows.between?(1, 200)

        records = [[0, 'r', size.join('x')], *records] if records.any? { |_time, kind, _data| kind == 'r' }
        events = output_events(records, relative: relative)
        events = redaction.events(events) if redaction
        idle_limit ||= header['idle_time_limit']
        events = limit_idle(events, Float(idle_limit)) if idle_limit
        events = clip(events, from, to)
        events = still ? join_events(events) : fit_frames(events, columns, rows, framerate: framerate)
        status = records.reverse.find { |_time, kind, _data| kind == 'x' }&.last
        title = (header['title'] || 'Terminal Session').to_s
        title = redaction.apply([title]).first if redaction
        { columns: columns, rows: rows, title: title,
          events: events, exit_status: status && Integer(status) }
      rescue JSON::ParserError, KeyError, IndexError, TypeError, NoMethodError, ArgumentError => e
        raise ParseError, "Invalid asciicast recording: #{e.message}"
      end

      # Version 1 is one JSON document with [delay, text] pairs, which are like the output events of version 3.
      def version1(content)
        return unless content.include?('"stdout"')

        raw = JSON.parse(content)
        return unless raw.is_a?(Hash) && raw['stdout'].is_a?(Array)

        header = { 'version' => 3, 'term' => { 'cols' => raw['width'], 'rows' => raw['height'] }, 'title' => raw['title'] }
        [header, *raw['stdout'].map { |delay, text| [delay, 'o', text] }]
      rescue JSON::ParserError
        nil
      end

      def parse_lines(content)
        content.each_line.with_index(1).filter_map do |line, number|
          JSON.parse(line) unless line.strip.empty? || line.start_with?('#')
        rescue JSON::ParserError
          raise ArgumentError, "line #{number} is not valid JSON"
        end
      end

      def limit_idle(events, seconds)
        events.map { |event| event.merge(delay: [event[:delay], seconds].min) }
      end

      # Keeps what is shown between two times in seconds. The first event draws the screen as it was at the start.
      def clip(events, from, to)
        return events unless from || to

        from ||= 0.0
        to ||= Float::INFINITY
        raise ValidationError, '--from must be before --to' if from.positive? && from >= to

        clock = 0.0
        timed = events.select { |event| event.fetch(:visible, true) }.map { |event| [event, clock, clock = (clock + event[:delay]).round(6)] }
        before, shown = timed.partition { |_event, _start, finish| from.positive? && finish <= from }
        raise ValidationError, "--from is after the end of the recording (#{clock.round(3)} seconds)" if shown.empty? && before.any?

        earlier = before.map { |event,| event[:text] }.join
        shown.select { |_event, start,| start <= to }.each_with_index.map do |(event, start, finish), index|
          event.merge(text: index.zero? ? earlier + event[:text] : event[:text], delay: [finish, to].min - [start, from].max)
        end
      end

      def largest_size(size, records)
        sizes = records.filter_map { |_time, kind, data| data.split('x').map { |value| Integer(value) } if kind == 'r' }
        [size, *sizes].transpose.map(&:max)
      end

      def output_events(records, relative:)
        clock = 0.0
        output = records.filter_map do |time, kind, data|
          clock = relative ? clock + Float(time) : Float(time)
          raise ArgumentError, 'invalid event time' unless clock.finite?

          case kind
          when 'o' then [clock, String(data)]
          when 'r' then [clock, Screen.resize_sequence(*data.split('x').map { |value| Integer(value) })]
          end
        end
        output.unshift([0.0, '']) if output.any? && output.first.first.positive?
        output.each_with_index.map do |(time, text), index|
          following = output[index + 1]&.first || clock
          { text: text, delay: [following - time, 0.0].max, visible: true }
        end
      end

      def join_events(events)
        [{ text: events.map { |event| event[:text] }.join, delay: events.sum { |event| event[:delay] }, visible: true }]
      end

      # Uses fewer frames until the screens of a busy recording fit the character limit for sessions.
      def fit_frames(events, columns, rows, limit: Config::DEFAULTS[:limits][:max_characters], framerate: nil)
        seconds = events.sum { |event| event[:delay] }
        shortest = framerate ? 1.0 / framerate : MIN_FRAME_SECONDS
        frames = MAX_FRAMES
        fitted = counted = count_characters(merge_frames(events, [shortest, seconds / frames].max), columns, rows)
        while frames > 1 && (characters = fitted.sum { |event| event[:characters] }) > limit
          frames = [(frames * 0.9 * limit / characters).floor, 1].max
          fitted = merge_frames(counted, [shortest, seconds / frames].max)
        end
        fitted.map { |event| event.reject { |key, _value| key == :characters } }
      end

      # Drawing every screen takes long, so it is done once; joined events show the screen of the last one.
      def count_characters(events, columns, rows)
        screen = Screen.new(columns: columns, rows: rows)
        events.map do |event|
          screen.feed(event[:text])
          event.merge(characters: screen.render_lines.sum { |line| line.length + 1 } + event[:delay].to_i.to_s.length + 4)
        end
      end

      # Joins output that arrives faster than one frame after each interval in seconds can show.
      def merge_frames(events, interval)
        events.each_with_object([]) do |event, merged|
          last = merged.last
          if last && last[:delay] < interval - 0.0005
            merged[-1] = event.merge(text: last[:text] + event[:text], delay: last[:delay] + event[:delay])
          else
            merged << event
          end
        end
      end
    end
  end
end
