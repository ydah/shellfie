# frozen_string_literal: true

require_relative 'ansi_normalization'
require_relative 'text_metrics'

module Shellfie
  module Terminal
    # Covers text that matches patterns with as many asterisks as it has columns, one line of output at a time.
    class Redaction
      CONTROL = %r{(\e(?:\]|P|_|\^).*?(?:\a|\e\\)|\e\[[0-?]*[ -/]*[@-~]|\e[ -/]*[0-~])}m
      INCOMPLETE_CONTROL = %r{\e(?:(?:\]|P|_|\^)(?:(?!\a|\e\\).)*|\[[0-?]*[ -/]*|[ -/]*)\z}m
      STRING_CONTROL = /\A\e[\]P_^]/
      # Text goes on after these, such as where the color changes; other sequences move the cursor.
      INLINE_CONTROL = /\A\e(?!\[)|[mKhl]\z/
      # Stand for covered characters of 1 to 4 bytes, so that positions stay the same.
      MARKS = { 1 => "\0", 2 => "\u0080", 3 => "\ufffe", 4 => "\u{10fffe}" }.freeze
      private_constant :CONTROL, :INCOMPLETE_CONTROL, :STRING_CONTROL, :INLINE_CONTROL, :MARKS

      def initialize(patterns)
        @patterns = patterns
        @found = []
      end

      def unused
        @patterns - @found
      end

      # Takes the parts of one output, because what a pattern matches can begin in one part and end in a later one.
      def apply(texts)
        groups = complete(texts).map { |text| text.split(CONTROL) }
        plain = groups.flat_map { |pieces| pieces.each_with_index.map { |piece, index| plain_text(piece, index) } }.join
        covered = plain.each_line.map { |line| cover(line) }.join
        offset = 0
        groups.map do |pieces|
          pieces.each_with_index.map do |piece, index|
            size = plain_text(piece, index).bytesize
            part = covered.byteslice(offset, size)
            offset += size
            index.odd? ? redact_control(piece) : redact_text(piece, part)
          end.join
        end
      end

      # Redacts the events of a recording, and the screens that some of them have.
      def events(events)
        texts = events.map { |event| event.fetch(:visible, true) ? event[:text].to_s : '' }
        events.zip(apply(texts)).map do |event, text|
          event.merge(text: text, **(event[:screen] ? { screen: screen(event[:screen]) } : {}))
        end
      end

      def screen(lines)
        apply([lines.join("\n")]).first.split("\n", -1)
      end

      private

      # Moves a sequence that goes on in the next part there.
      def complete(texts)
        rest = ''
        parts = texts.map do |text|
          text = rest + ANSINormalization.seven_bit(text)
          rest = text[INCOMPLETE_CONTROL].to_s
          text.delete_suffix(rest)
        end
        rest.empty? ? parts : [*parts[0...-1], parts.last + rest]
      end

      def plain_text(piece, index)
        return piece.tr("\r", "\n") if index.even?

        piece.match?(INLINE_CONTROL) ? '' : "\n"
      end

      def cover(line)
        covered = @patterns.select { |pattern| line.match?(pattern) }.map do |pattern|
          @found |= [pattern]
          line.gsub(pattern) { |match| match.gsub(/[^\n]/) { |character| MARKS[character.bytesize] } }
        end
        return line if covered.empty?

        covered.reduce do |left, right|
          left.chars.zip(right.chars, line.chars).map { |one, other, original| one == original ? other : one }.join
        end
      end

      # Links and titles are not visible in images, but files such as SVG and recordings contain them.
      def redact_control(sequence)
        sequence.match?(STRING_CONTROL) && cover(sequence) != sequence ? '' : sequence
      end

      def redact_text(text, covered)
        return text if text.tr("\r", "\n") == covered

        text.chars.zip(covered.chars).map do |character, other|
          other == MARKS[character.bytesize] && other != character ? '*' * TextMetrics.cell_width(character) : character
        end.join
      end
    end
  end
end
