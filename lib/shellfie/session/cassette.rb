# frozen_string_literal: true

require 'json'
require_relative '../errors'
require_relative '../output_writer'
require_relative '../session'
require_relative '../terminal/asciicast'

module Shellfie
  module Session
    class Cassette
      MAX_BYTES = 32 * 1_048_576
      MAX_EVENTS = 10_000
      TOP_LEVEL_KEYS = %i[version title columns rows events captures exit_status].freeze
      EVENT_KEYS = %i[text delay visible status screen].freeze

      def self.write(path, session)
        OutputWriter.write(path, extension: 'json') do |temporary_path|
          json = JSON.pretty_generate(session.to_h)
          raise ResourceLimitError, "Cassette is too large (max #{MAX_BYTES} bytes)" if json.bytesize > MAX_BYTES

          File.write(temporary_path, json)
        end
      end

      def self.read(path, **edits)
        raise ParseError, "Cassette file not found: #{path}" unless File.file?(path)

        content = File.open(path, 'rb') { |file| file.read(MAX_BYTES + 1).to_s }
        raise ParseError, "Cassette is too large (max #{MAX_BYTES} bytes)" if content.bytesize > MAX_BYTES

        raw = parse(content, **edits)
        Recording.new(
          columns: raw[:columns],
          rows: raw[:rows],
          title: raw[:title],
          events: raw[:events] || [],
          captures: raw[:captures] || {},
          exit_status: raw[:exit_status]
        )
      rescue JSON::ParserError => e
        raise ParseError, "Invalid cassette: #{e.message}"
      end

      def self.parse(content, idle_limit: nil, framerate: nil, from: nil, to: nil, still: false, redaction: nil)
        text = content.dup.force_encoding(Encoding::UTF_8).scrub.delete_prefix("\uFEFF")
        if Terminal::Asciicast.recording?(text)
          raw = Terminal::Asciicast.parse(text, idle_limit: idle_limit, framerate: framerate, from: from, to: to, still: still,
                                                redaction: redaction)
          validate(raw.merge(version: 1))
          return raw
        end

        raw = JSON.parse(text, symbolize_names: true)
        validate(raw)
        events = raw[:events] || []
        raw = raw.merge(title: redaction.apply([raw[:title]]).first) if redaction
        events = redaction.events(events) if redaction
        events = Terminal::Asciicast.limit_idle(events, idle_limit) if idle_limit
        events = Terminal::Asciicast.clip(events, from, to)
        events = Terminal::Asciicast.merge_frames(events.select { |event| event.fetch(:visible, true) }, 1.0 / framerate) if framerate
        raw.merge(events: events)
      end

      def self.validate(raw)
        raise ParseError, 'Cassette must be a JSON object' unless raw.is_a?(Hash)
        raise ParseError, 'Unsupported cassette version' unless raw[:version] == 1
        raise ParseError, 'Unknown cassette key' unless (raw.keys - TOP_LEVEL_KEYS).empty?
        raise ParseError, 'Cassette title must be a string' unless raw[:title].is_a?(String)

        validate_dimensions(raw)
        validate_events(raw[:events] || [])
        validate_captures(raw[:captures] || {})
        validate_exit_status(raw[:exit_status])
      end

      def self.validate_dimensions(raw)
        unless raw[:columns].is_a?(Integer) && raw[:columns].between?(1, 500) &&
               raw[:rows].is_a?(Integer) && raw[:rows].between?(1, 200)
          raise ParseError, 'Invalid cassette dimensions'
        end
      end

      def self.validate_events(events)
        raise ParseError, 'Cassette events must be an array' unless events.is_a?(Array)
        raise ParseError, 'Cassette has too many events' if events.size > MAX_EVENTS

        events.each_with_index do |event, index|
          next if valid_event?(event)

          raise ParseError, "Invalid cassette event at index #{index}"
        end
      end

      def self.valid_event?(event)
        event.is_a?(Hash) &&
          (event.keys - EVENT_KEYS).empty? &&
          event[:text].is_a?(String) &&
          event[:delay].is_a?(Numeric) && event[:delay].finite? && event[:delay] >= 0 &&
          [true, false].include?(event.fetch(:visible, true)) &&
          (!event.key?(:screen) || (event[:screen].is_a?(Array) && event[:screen].all?(String))) &&
          (event[:status].nil? || (event[:status].is_a?(Integer) && event[:status].between?(0, 255)))
      end

      def self.validate_captures(captures)
        unless captures.is_a?(Hash) && captures.all? do |name, lines|
          name.is_a?(Symbol) && lines.is_a?(Array) && lines.all?(String)
        end
          raise ParseError, 'Cassette captures must map names to arrays of strings'
        end
      end

      def self.validate_exit_status(status)
        return if status.nil? || (status.is_a?(Integer) && status.between?(0, 255))

        raise ParseError, 'Invalid cassette exit status'
      end

      private_class_method :validate_dimensions, :validate_events, :valid_event?, :validate_captures,
                           :validate_exit_status
    end
  end
end
