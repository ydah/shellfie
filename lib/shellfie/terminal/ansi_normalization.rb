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
      LINE_DRAWING = ['`afgjklmnopqrstuvwxyz{|}~', '◆▒°±┘┐┌└┼⎺⎻─⎼⎽├┤┴┬│≤≥π≠£·'].freeze

    module_function

      # Replaces 8-bit control characters such as U+009B with the escape sequences that they stand for.
      def seven_bit(text)
        text = TextMetrics.utf8(text)
        text.ascii_only? ? text : text.gsub(/[\u0080-\u009f]/) { |character| "\e#{(character.ord - 0x40).chr}" }
      end

      def initial_charsets
        { active: '(', '(' => 'B', ')' => 'B' }
      end

      # Updates `charsets`, so that a caller can keep the character sets for its next line.
      def normalize(text, tab_width: 8, osc_policy: 'ignore', charsets: initial_charsets)
        text = TextMetrics.utf8(text)
        return text unless charsets[charsets[:active]] == '0' || text.gsub(ANSI_REGEX, '').match?(CONTROL_CHARACTER_REGEX)

        text = text.gsub(STRING_CONTROL_REGEX, '').gsub(INCOMPLETE_STRING_CONTROL_REGEX, '')
        text = text.gsub(OSC_REGEX) do |sequence|
          osc_policy == 'ignore' || !sequence.start_with?("\e]8;") ? '' : sequence
        end
        apply_line_controls(text, tab_width: tab_width, charsets: charsets)
      end

      def apply_line_controls(text, tab_width:, charsets:)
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

          if scanner.scan(/\e([()])([0-~])/)
            charsets[scanner[1]] = scanner[2]
            next
          end

          if scanner.scan(/[\x0e\x0f]/)
            charsets[:active] = scanner.matched == "\x0e" ? ')' : '('
            next
          end

          next if scanner.skip(OTHER_ESCAPE_REGEX)

          character = scanner.scan(/\X/)
          character = character.tr(*LINE_DRAWING) if charsets[charsets[:active]] == '0'
          buffer.write_character(character)
        end

        buffer.to_s
      end
    end
  end
end
