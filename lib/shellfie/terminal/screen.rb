# frozen_string_literal: true

require_relative 'text_metrics'
require_relative 'ansi_parser'

module Shellfie
  module Terminal
    class Screen
      CSI = %r{\A\e\[([<-?]?)([0-?]*)([ -/]*)([@-~])\z}
      STRING_CONTROL = /\e(?:\]|P|_|\^).*?(?:\a|\e\\)/m
      TOKENS = %r{
        [\ -~]+(?![^\x00-\x7f])|#{STRING_CONTROL}|\e\[[0-?]*[\ -/]*[@-~]|\e[\ -/]+[0-~]|\e[0-OQ-WYZ\\`-~]|
        [\x00-\x1a\x7f]|\X
      }mx
      MAX_PENDING_CONTROL_BYTES = 1_048_576
      SGR = /\A\e\[[\d;:]*m\z/
      # A sequence that only Shellfie knows, for recordings of terminals that change their size.
      SIZE = /\e_shellfie:size=(\d{1,3}x\d{1,3})\e\\/
      CONTINUATION = Object.new.freeze
      # Full-screen programs write millions of characters, and one string for each of them keeps the GC busy.
      ASCII = Array.new(128) { |code| code.chr(Encoding::UTF_8).freeze }.freeze

      Cell = Struct.new(:text, :style)
      private_constant :Cell, :ASCII

      attr_reader :row, :column

      def self.resize_sequence(columns, rows)
        "\e_shellfie:size=#{columns}x#{rows}\e\\"
      end

      def initialize(columns: 80, rows: 24, tab_width: 8, graphics_policy: 'ignore')
        @largest_size = [columns, rows]
        @columns = columns
        @rows = rows
        @tab_width = tab_width
        @graphics_policy = graphics_policy
        @pending_control = +''
        @discarding_control = nil
        @discard_control_tail = +''
        reset
      end

      # The size of the screen that holds every size that the terminal has.
      def columns
        @largest_size.first
      end

      def rows
        @largest_size.last
      end

      def feed(text)
        input = discard_control_prefix(ANSINormalization.seven_bit(text.to_s))
        input = @pending_control << input
        if @graphics_policy == 'error' && input.match?(ANSINormalization::GRAPHICS_CONTROL_PREFIX)
          raise ValidationError,
                'Terminal graphics are not supported; use window.graphics_policy: ignore to discard them'
        end

        input, @pending_control = split_incomplete_control(input)
        input.scan(TOKENS).each { |token| apply_token(token) }
        self
      end

      def lines
        visible_rows.map do |cells|
          cells.reject do |cell|
            cell.equal?(CONTINUATION)
          end.map { |cell| cell&.text || ' ' }.join.rstrip
        end
      end

      def render_lines
        visible_rows.map { |cells| render_row(cells) }
      end

      def to_s
        lines.join("\n")
      end

      private

      def reset
        @row = @column = 0
        @primary_state = nil
        @last_grapheme = nil
        @tab_stops = (0...@columns).step(@tab_width).to_a
        reset_modes
        @cells = blank_rows
      end

      def reset_modes
        @scroll_top = 0
        @scroll_bottom = @rows - 1
        @wrap_pending = false
        @autowrap = true
        @insert = false
        @origin = false
        @charsets = { '(' => 'B', ')' => 'B' }
        @active_charset = '('
        use_parser(ANSIParser.new)
        @saved_cursor = [0, 0, *cursor_state.drop(2)]
      end

      def use_parser(parser)
        @ansi_parser = parser
        update_style
      end

      def update_style
        @style = @ansi_parser.style.freeze
        @blank_style = @style.background && ANSIParser.new.style.tap { |style| style.background = @style.background }.freeze
      end

      def cursor_state
        [@row, @column, @ansi_parser.dup, @charsets.dup, @active_charset, @origin]
      end

      def restore_cursor
        @wrap_pending = false
        row, column, parser, charsets, @active_charset, @origin = @saved_cursor
        @row = [row, @rows - 1].min
        @column = [column, @columns - 1].min
        @charsets = charsets.dup
        use_parser(parser.dup)
      end

      # ponytail: cuts long lines off; wrap them again if recordings of shells look wrong after a change of size.
      def resize(columns, rows)
        columns = columns.clamp(1, @largest_size.first)
        rows = rows.clamp(1, @largest_size.last)
        @cells, @row = resized_cells(@cells, @row, columns, rows)
        if @primary_state
          cells, row, column, cursor = @primary_state
          @primary_state = [*resized_cells(cells, row, columns, rows), [column, columns - 1].min, cursor, 0, rows - 1, false]
        end
        @tab_stops = @tab_stops.select { |stop| stop < columns } | (@columns...columns).select { |stop| (stop % @tab_width).zero? }
        @columns = columns
        @rows = rows
        @column = [@column, columns - 1].min
        @scroll_top = 0
        @scroll_bottom = rows - 1
        @wrap_pending = false
      end

      # Rows at the top go first, so that the cursor stays on the screen.
      def resized_cells(cells, row, columns, rows)
        hidden = [row - rows + 1, 0].max
        kept = cells.drop(hidden).first(rows).map do |line|
          width = line[columns].equal?(CONTINUATION) ? columns - 1 : [columns, line.size].min
          line.first(width) + Array.new(columns - width)
        end
        [kept + Array.new(rows - kept.size) { Array.new(columns) }, row - hidden]
      end

      def blank_cell
        @blank_style && Cell.new(' ', @blank_style)
      end

      def blank_row
        Array.new(@columns) { blank_cell }
      end

      def blank_rows
        Array.new(@rows) { blank_row }
      end

      def render_row(cells)
        visible = cells.reject { |cell| cell.equal?(CONTINUATION) }
        last = visible.rindex { |cell| cell && (cell.text != ' ' || visible_blank?(cell.style)) }
        return '' unless last

        visible[0..last].chunk_while { |left, right| left&.style == right&.style }.map do |group|
          styled_text(group.first&.style, group.map { |cell| cell&.text || ' ' }.join)
        end.join
      end

      def visible_blank?(style)
        style.background || style.reverse || style.underline || style.strikethrough || style.overline
      end

      def apply_token(token)
        return write_ascii(token) if token.match?(/\A[ -~]+\z/)
        return apply_osc(token) if token.start_with?("\e]")
        return apply_sgr(token[2...-1]) if token.match?(SGR)

        match = CSI.match(token)
        return apply_control_or_text(token) unless match

        _all, prefix, params, intermediates, command = match.to_a
        return reset_modes if token == "\e[!p"
        return unless intermediates.empty? && ['', '?'].include?(prefix)

        if command == 'm'
          return unless prefix.empty?

          return apply_sgr(params)
        end

        apply_csi(prefix, params, command)
      end

      def apply_sgr(params)
        @ansi_parser.apply_sgr(params)
        update_style
      end

      def apply_osc(token)
        @ansi_parser.apply_osc(token[2..].sub(/(?:\a|\e\\)\z/, ''))
        update_style
      end

      def apply_control_or_text(token)
        case token
        when "\r" then @column = 0
                       @wrap_pending = false
        when "\n", "\v", "\f" then newline(reset_column: false)
        when "\b" then @column = [@column - 1, 0].max
                       @wrap_pending = false
        when "\t"
          move_cursor('I', 1)
          @wrap_pending = false
        when "\x0e" then @active_charset = ')'
        when "\x0f" then @active_charset = '('
        when /\A\e([()])(.)\z/ then @charsets[Regexp.last_match(1)] = Regexp.last_match(2)
        when "\e7" then @saved_cursor = cursor_state
        when "\e8" then restore_cursor
        when "\ec" then reset
        when "\eD" then newline(reset_column: false)
        when "\eE" then newline
        when "\eM" then reverse_index
        when SIZE then resize(*Regexp.last_match(1).split('x').map(&:to_i))
        when "\eH" then @tab_stops = (@tab_stops | [@column]).sort
        when /\A[\x00-\x1f\x7f]/ then nil
        else write(token)
        end
      end

      def apply_csi(prefix, params, command)
        values = params.split(';').map { |value| Integer(value, 10, exception: false) || 0 }
        return change_private_mode(command, values) if prefix == '?' && %w[h l].include?(command)
        return if prefix == '?' && !%w[J K].include?(command)

        @wrap_pending = false
        amount = [values.first.to_i.positive? ? values.first : 1, [@columns, @rows].max].min
        return move_cursor(command, amount) if %w[A B C D E F G I Z ` a d e].include?(command)

        case command
        when 'H', 'f' then position(values)
        when 'J' then erase_display(values.first || 0)
        when 'K' then erase_line(values.first || 0)
        when '@' then insert_characters(amount)
        when 'P' then delete_characters(amount)
        when 'L' then insert_lines(amount)
        when 'M' then delete_lines(amount)
        when 'X' then erase_cells(@column...[@column + amount, @columns].min)
        when 'S' then scroll_up(amount)
        when 'T' then scroll_down(amount) if values.size <= 1
        when 'b' then repeat_last_grapheme(amount)
        when 'h', 'l' then @insert = command == 'h' if values.include?(4)
        when 'g' then clear_tab_stops(values.first || 0)
        when 's' then @saved_cursor = cursor_state
        when 'u' then restore_cursor
        when 'r' then update_scroll_region(values)
        end
      end

      def change_private_mode(command, values)
        enabled = command == 'h'
        @autowrap = enabled if values.include?(7)
        if values.include?(6)
          @origin = enabled
          position([])
        end
        return if (values & [47, 1047, 1049]).empty?

        enabled ? enter_alternate_screen : leave_alternate_screen
      end

      def clear_tab_stops(mode)
        @tab_stops = [] if mode == 3
        @tab_stops -= [@column] if mode.zero?
      end

      def repeat_last_grapheme(amount)
        amount.times { write(@last_grapheme) } if @last_grapheme
      end

      def move_cursor(command, amount)
        case command
        when 'A' then @row = [@row - amount, 0].max
        when 'B', 'e' then @row = [@row + amount, @rows - 1].min
        when 'C', 'a' then @column = [@column + amount, @columns - 1].min
        when 'D' then @column = [@column - amount, 0].max
        when 'E' then @row = [@row + amount, @rows - 1].min
                      @column = 0
        when 'F' then @row = [@row - amount, 0].max
                      @column = 0
        when 'G', '`' then @column = [amount - 1, @columns - 1].min
        when 'I' then @column = @tab_stops.select { |stop| stop > @column }[amount - 1] || (@columns - 1)
        when 'Z' then @column = @tab_stops.select { |stop| stop < @column }[-amount] || 0
        when 'd' then @row = absolute_row(amount)
        end
      end

      def write_ascii(text)
        text = text.tr(*ANSINormalization::LINE_DRAWING) if @charsets[@active_charset] == '0'
        @last_grapheme = text[-1]
        index = 0
        while index < text.length
          newline if @wrap_pending
          count = [text.length - index, @columns - @column].min
          insert_characters(count) if @insert
          write_cells(text[index, count])
          index += count
          next unless @column >= @columns

          @column = @columns - 1
          @wrap_pending = @autowrap
          index = [index, text.length - 1].max unless @autowrap
        end
      end

      def write_cells(text)
        cells = @cells[@row]
        clear_wide_cell(@row, @column)
        (text.ascii_only? ? ASCII.values_at(*text.bytes) : text.chars).each do |char|
          cells[@column] = Cell.new(char, @style)
          @column += 1
        end
        cells[@column] = nil if cells[@column].equal?(CONTINUATION)
      end

      def write(grapheme)
        return if append_to_previous_grapheme(grapheme)

        width = TextMetrics.grapheme_width(grapheme)
        return if width.zero?

        newline if @wrap_pending
        if @column + width > @columns
          @autowrap ? newline : @column = [@columns - width, 0].max
        end

        @last_grapheme = grapheme
        insert_characters(width) if @insert
        clear_wide_cell(@row, @column)
        clear_wide_cell(@row, @column + 1) if width == 2
        @cells[@row][@column] = Cell.new(grapheme, @style)
        @cells[@row][@column + 1] = CONTINUATION if width == 2 && @column + 1 < @columns
        @column += width
        return unless @column >= @columns

        @column = @columns - 1
        @wrap_pending = @autowrap
      end

      def append_to_previous_grapheme(grapheme)
        return if grapheme.ascii_only? || (@column.zero? && !@wrap_pending)

        owner_column = @wrap_pending ? @column : @column - 1
        owner_column -= 1 if @cells[@row][owner_column].equal?(CONTINUATION)
        owner = @cells[@row][owner_column]
        return unless owner && (owner.text + grapheme).match?(/\A\X\z/)

        old_width = TextMetrics.grapheme_width(owner.text)
        owner.text += grapheme
        new_width = TextMetrics.grapheme_width(owner.text)
        if old_width == 1 && new_width == 2 && owner_column + 1 < @columns
          clear_wide_cell(@row, owner_column + 1)
          @cells[@row][owner_column + 1] = CONTINUATION
          @column += 1
          if @column >= @columns
            @column = @columns - 1
            @wrap_pending = true
          end
        end
        owner
      end

      def newline(reset_column: true)
        @wrap_pending = false
        if @row == @scroll_bottom
          scroll_up(1)
          @column = 0 if reset_column
          return
        end

        if @row == @rows - 1
          @column = 0 if reset_column
          return
        end

        @row += 1
        @column = 0 if reset_column
      end

      def reverse_index
        @wrap_pending = false
        if @row == @scroll_top
          scroll_down(1)
        else
          @row = [@row - 1, 0].max
        end
      end

      def scroll_up(amount)
        amount.times do
          @cells.delete_at(@scroll_top)
          @cells.insert(@scroll_bottom, blank_row)
        end
      end

      def scroll_down(amount)
        amount.times do
          @cells.delete_at(@scroll_bottom)
          @cells.insert(@scroll_top, blank_row)
        end
      end

      def update_scroll_region(values)
        top = (values[0].to_i.nonzero? || 1) - 1
        bottom = (values[1].to_i.nonzero? || @rows) - 1
        return unless top.between?(0, @rows - 1) && bottom.between?(0, @rows - 1) && top < bottom

        @scroll_top = top
        @scroll_bottom = bottom
        position([])
      end

      def enter_alternate_screen
        return if @primary_state

        @primary_state = [@cells, @row, @column, @saved_cursor, @scroll_top, @scroll_bottom, @wrap_pending]
        @cells = blank_rows
        @row = @column = @scroll_top = 0
        @wrap_pending = false
        @scroll_bottom = @rows - 1
        @saved_cursor = cursor_state
      end

      def leave_alternate_screen
        return unless @primary_state

        @cells, @row, @column, @saved_cursor, @scroll_top, @scroll_bottom, @wrap_pending = @primary_state
        @primary_state = nil
      end

      def position(values)
        @wrap_pending = false
        @row = absolute_row(values[0].to_i)
        @column = [[(values[1].to_i.nonzero? || 1) - 1, 0].max, @columns - 1].min
      end

      # In origin mode, rows count from the top of the scroll region and stay inside it.
      def absolute_row(number)
        top, bottom = @origin ? [@scroll_top, @scroll_bottom] : [0, @rows - 1]
        (top + [number, 1].max - 1).clamp(top, bottom)
      end

      def erase_display(mode)
        case mode
        when 1
          (0...@row).each { |index| @cells[index] = blank_row }
          erase_line(1)
        when 2
          @cells = blank_rows
        when 3
          nil # Only clears lines that scrolled off the screen, which are not kept.
        else
          erase_line(0)
          ((@row + 1)...@rows).each { |index| @cells[index] = blank_row }
        end
      end

      def erase_line(mode)
        range = case mode
                when 1 then 0..@column
                when 2 then 0...@columns
                else @column...@columns
                end
        erase_cells(range)
      end

      def erase_cells(range)
        range.each do |index|
          clear_wide_cell(@row, index)
          @cells[@row][index] = blank_cell
        end
      end

      def insert_characters(amount)
        amount.times { @cells[@row].insert(@column, blank_cell) }
        @cells[@row] = @cells[@row].first(@columns)
        repair_wide_cells(@row)
      end

      def delete_characters(amount)
        (@column...[@column + amount, @columns].min).each { |index| clear_wide_cell(@row, index) }
        @cells[@row].slice!(@column, amount)
        @cells[@row].concat(Array.new(amount) { blank_cell }).slice!(@columns..)
        repair_wide_cells(@row)
      end

      def insert_lines(amount)
        return unless @row.between?(@scroll_top, @scroll_bottom)

        [amount, @scroll_bottom - @row + 1].min.times do
          @cells.insert(@row, blank_row)
          @cells.delete_at(@scroll_bottom + 1)
        end
      end

      def delete_lines(amount)
        return unless @row.between?(@scroll_top, @scroll_bottom)

        [amount, @scroll_bottom - @row + 1].min.times do
          @cells.delete_at(@row)
          @cells.insert(@scroll_bottom, blank_row)
        end
      end

      def clear_wide_cell(row, column)
        @cells[row][column - 1] = nil if column.positive? && @cells[row][column].equal?(CONTINUATION)
        @cells[row][column + 1] = nil if @cells[row][column + 1].equal?(CONTINUATION)
      end

      def repair_wide_cells(row)
        @cells[row].each_with_index do |cell, column|
          if cell.equal?(CONTINUATION)
            owner = column.positive? && @cells[row][column - 1]
            @cells[row][column] = nil unless owner && TextMetrics.grapheme_width(owner.text) == 2
          elsif cell && TextMetrics.grapheme_width(cell.text) == 2 && !@cells[row][column + 1].equal?(CONTINUATION)
            @cells[row][column] = nil
          end
        end
      end

      def split_incomplete_control(text)
        starts = ["\e]", "\eP", "\e_", "\e^"].filter_map { |prefix| text.rindex(prefix) }
        if (start = starts.max) && !text[start..].match?(/\A#{STRING_CONTROL}/o)
          tail = text[start..]
          if tail.bytesize > MAX_PENDING_CONTROL_BYTES
            @discarding_control = :string
            return [text[0...start], +'']
          end
          return [text[0...start], tail]
        end
        if (start = text.rindex("\e[")) && text[start..].match?(%r{\A\e\[[0-?]*[ -/]*\z})
          tail = text[start..]
          if tail.bytesize > MAX_PENDING_CONTROL_BYTES
            @discarding_control = :csi
            return [text[0...start], +'']
          end
          return [text[0...start], tail]
        end
        if (start = text.rindex(%r{\e[ -/]*\z})) && text.length - start <= 8
          return [text[0...start], text[start..]]
        end

        [text, +'']
      end

      def discard_control_prefix(text)
        return text unless @discarding_control

        text = @discard_control_tail << text
        @discard_control_tail = +''
        finish = if @discarding_control == :csi
                   final = text.index(/[@-~]/)
                   final && (final + 1)
                 else
                   bell = text.index("\a")
                   st = text.index("\e\\")
                   [bell && (bell + 1), st && (st + 2)].compact.min
                 end
        unless finish
          @discard_control_tail = +"\e" if @discarding_control == :string && text.end_with?("\e")
          return ''
        end

        @discarding_control = nil
        text[finish..].to_s
      end

      def visible_rows
        last = @cells.rindex { |cells| cells.any? { |cell| cell && !cell.equal?(CONTINUATION) } } || 0
        @cells[0..last]
      end

      def styled_text(style, text)
        return text unless style

        codes = style_codes(style)
        text = "\e[#{codes.join(';')}m#{text}\e[0m" unless codes.empty?
        style.link ? "\e]8;;#{style.link}\e\\#{text}\e]8;;\e\\" : text
      end

      def style_codes(style)
        codes = []
        codes << 1 if style.bold
        codes << 2 if style.dim
        codes << 3 if style.italic
        if style.underline
          underline_code = { double: 21, curly: '4:3', dotted: '4:4', dashed: '4:5' }.fetch(style.underline_style, 4)
          codes << underline_code
        end
        codes.concat(color_codes(style.underline_color, 58)) if style.underline_color
        codes << 5 if style.blink
        codes << 8 if style.conceal
        codes << 7 if style.reverse
        codes << 9 if style.strikethrough
        codes << 53 if style.overline
        codes.concat(color_codes(style.foreground, 38)) if style.foreground
        codes.concat(color_codes(style.background, 48)) if style.background
        codes
      end

      def color_codes(color, prefix)
        if color.is_a?(Symbol)
          return [58, 5, ANSIColors.standard_colors.index(color)] if prefix == 58

          return [(prefix == 38 ? ANSIColors::COLORS : ANSIColors::BG_COLORS).key(color)]
        end
        return [] unless color.match?(/\A#[0-9a-fA-F]{6}\z/)

        [prefix, 2, color[1, 2].to_i(16), color[3, 2].to_i(16), color[5, 2].to_i(16)]
      end
    end
  end
end
