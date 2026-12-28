# frozen_string_literal: true

require 'strscan'
require_relative 'ansi_line_buffer'

module Shellfie
  module Terminal
    module ANSINormalization
      ANSI_REGEX = /\e\[([0-9;:]*)m/
      OSC_REGEX = /\e\].*?(?:\a|\e\\)/
      STRING_CONTROL_REGEX = /\e(?:P|_|\^).*?(?:\a|\e\\)/m
      INCOMPLETE_STRING_CONTROL_REGEX = /\e(?:P|_|\^).*\z/m
      GRAPHICS_CONTROL_PREFIX = /\e(?:_G|P[0-9;?]*q|\]1337;File=)/
      OTHER_ESCAPE_REGEX = %r{\e\[[0-?]*[ -/]*[@-~]|\e[ -/]+[0-~]|\e[0-OQ-WYZ\\`-~]}
      CONTROL_CHARACTER_REGEX = /[\x00-\x1f\x7f]/

    module_function

      def normalize(text, tab_width: 8, osc_policy: 'ignore')
        text = TextMetrics.utf8(text)
        return text unless text.gsub(ANSI_REGEX, '').match?(CONTROL_CHARACTER_REGEX)

        text = text.gsub(STRING_CONTROL_REGEX, '').gsub(INCOMPLETE_STRING_CONTROL_REGEX, '')
        text = text.gsub(OSC_REGEX) do |sequence|
          osc_policy == 'ignore' || !sequence.start_with?("\e]8;") ? '' : sequence
        end
        apply_line_controls(text, tab_width: tab_width)
      end

      def apply_line_controls(text, tab_width: 8)
        buffer = ANSILineBuffer.new(tab_width: tab_width)
        scanner = StringScanner.new(text)

        until scanner.eos?
          if scanner.scan(ANSI_REGEX)
            buffer.write_escape(scanner.matched)
            next
          end

          if scanner.scan(OSC_REGEX)
            buffer.write_escape(scanner.matched)
            next
          end

          if scanner.scan(/\e\[([0-9;?]*)[JK]/)
            buffer.clear(scanner.matched[-1], scanner[1])
            next
          end

          if scanner.scan(/\e\[([0-9;?]*)[CDG]/)
            buffer.move(scanner.matched[-1], scanner[1])
            next
          end

          if scanner.scan(/\e\[([0-9;?]*)[Hf]/)
            buffer.position(scanner[1])
            next
          end

          next if scanner.skip(OTHER_ESCAPE_REGEX)

          buffer.write_character(scanner.scan(/\X/))
        end

        buffer.to_s
      end
    end
  end
end
