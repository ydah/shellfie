# frozen_string_literal: true

module Shellfie
  module Rendering
    # Shapes of box drawing, block, and braille characters and Powerline separators. Fonts leave gaps between lines or lack them,
    # so terminals draw these themselves.
    module BoxDrawing
      # The weight of the arms up, right, down, and left: 0 none, 1 light, 2 heavy, 3 double.
      ARMS = {
        0x2500 => %w[0101 0202 1010 2020],
        0x250c => %w[0110 0210 0120 0220 0011 0012 0021 0022 1100 1200 2100 2200 1001 1002 2001 2002
                     1110 1210 2110 1120 2120 2210 1220 2220 1011 1012 2011 1021 2021 2012 1022 2022
                     0111 0112 0211 0212 0121 0122 0221 0222 1101 1102 1201 1202 2101 2102 2201 2202
                     1111 1112 1211 1212 2111 1121 2121 2112 2211 1122 1221 2212 1222 2122 2221 2222],
        0x2550 => %w[0303 3030 0310 0130 0330 0013 0031 0033 1300 3100 3300 1003 3001 3003 1310 3130 3330 1013 3031 3033
                     0313 0131 0333 1303 3101 3303 1313 3131 3333],
        0x2574 => %w[0001 1000 0100 0010 0002 2000 0200 0020 0201 1020 0102 2010]
      }.each_with_object({}) do |(first, arms), result|
        arms.each_with_index { |weights, index| result[[first + index].pack('U')] = weights.chars.map(&:to_i).freeze }
      end.freeze

      # Rectangles [left, top, right, bottom] in eighths of the cell.
      BLOCKS = {
        '▀' => [[0, 0, 8, 4]], '▐' => [[4, 0, 8, 8]], '▔' => [[0, 0, 8, 1]], '▕' => [[7, 0, 8, 8]],
        **('▁'..'█').each_with_index.to_h { |char, index| [char, [[0, 7 - index, 8, 8]]] },
        **('▉'..'▏').each_with_index.to_h { |char, index| [char, [[0, 0, 7 - index, 8]]] },
        **{ '▖' => 4, '▗' => 8, '▘' => 1, '▙' => 13, '▚' => 9, '▛' => 7, '▜' => 11, '▝' => 2, '▞' => 6, '▟' => 14 }
          .transform_values do |quadrants|
            [[0, 0, 4, 4], [4, 0, 8, 4], [0, 4, 4, 8], [4, 4, 8, 8]].select.with_index { |_, bit| quadrants[bit] == 1 }
          end
      }.freeze
      # The number of dashes in a cell, whether they are above each other, and the weight.
      DASHES = { 0x2504 => 3, 0x2508 => 4, 0x254c => 2 }.each_with_object({}) do |(first, count), result|
        [[false, 1], [false, 2], [true, 1], [true, 2]].each_with_index do |(vertical, weight), index|
          result[[first + index].pack('U')] = [count, vertical, weight].freeze
        end
      end.freeze
      # The column and row of every dot, in the order of the bits of the character.
      BRAILLE_DOTS = [[0, 0], [0, 1], [0, 2], [1, 0], [1, 1], [1, 2], [0, 3], [1, 3]].freeze
      BRAILLE = (0..255).to_h do |bits|
        [[0x2800 + bits].pack('U'), BRAILLE_DOTS.select.with_index { |_, bit| bits[bit] == 1 }.freeze]
      end.freeze
      SHADES = { '░' => 0.25, '▒' => 0.5, '▓' => 0.75 }.freeze
      # The horizontal and vertical direction of the ends of a rounded corner.
      ARCS = { '╭' => [1, 1], '╮' => [-1, 1], '╯' => [-1, -1], '╰' => [1, -1] }.freeze
      # The horizontal direction in which separators point.
      TRIANGLES = { "\ue0b0" => 1, "\ue0b2" => -1 }.freeze
      CHEVRONS = { "\ue0b1" => 1, "\ue0b3" => -1 }.freeze
      # Whether each line falls from the left to the right.
      DIAGONALS = { '╱' => [false], '╲' => [true], '╳' => [false, true] }.freeze
      CHARACTERS = [ARMS, BLOCKS, DASHES, BRAILLE, SHADES, ARCS, TRIANGLES, CHEVRONS, DIAGONALS].inject(:merge).freeze
      private_constant :CHARACTERS

      module_function

      def shape?(character)
        CHARACTERS.key?(character)
      end

      def light_width(font_size)
        [(font_size / 14.0).round, 1].max
      end

      # Returns the rectangles of { text:, x:, y:, width:, height: } cells by opacity, which is nil for solid shapes.
      def fills(cells, light)
        cells.group_by { |cell| SHADES[cell[:text]] }.transform_values do |items|
          all = items.flat_map do |cell|
            rectangles(cell[:text], cell[:width], cell[:height], light)
              .map { |x, y, width, height| [cell[:x] + x, cell[:y] + y, width, height] }
          end
          transpose(join(transpose(join(all))))
        end.reject { |_opacity, rectangles| rectangles.empty? }
      end

      # Joins rectangles of the same rows that touch or overlap, which makes long lines one rectangle.
      def join(rectangles)
        rectangles.group_by { |_x, y, _width, height| [y, height] }.flat_map do |(y, height), row|
          row.sort_by(&:first).each_with_object([]) do |(x, _y, width, _height), spans|
            if spans.any? && x <= spans.last.last
              spans.last[1] = [spans.last.last, x + width].max
            else
              spans << [x, x + width]
            end
          end.map { |first, last| [first, y, last - first, height] }
        end
      end

      def transpose(rectangles)
        rectangles.map { |x, y, width, height| [y, x, height, width] }
      end

      # Returns the paths of rounded corners, diagonals, and chevrons, for strokes as wide as a light line around whole pixels.
      def strokes(cells, light)
        cells.filter_map do |cell|
          position = cell.values_at(:x, :y, :width, :height)
          if ARCS.key?(cell[:text]) then arc(cell[:text], *position, light)
          elsif CHEVRONS.key?(cell[:text]) then separator(CHEVRONS[cell[:text]], *position)
          elsif DIAGONALS.key?(cell[:text]) then diagonals(DIAGONALS[cell[:text]], *position)
          end
        end
      end

      # Returns the paths of filled separators around whole pixels.
      def triangles(cells)
        cells.select { |cell| TRIANGLES.key?(cell[:text]) }
             .map { |cell| "#{separator(TRIANGLES[cell[:text]], *cell.values_at(:x, :y, :width, :height))} Z" }
      end

      def separator(direction, x, y, width, height)
        base, tip = direction.positive? ? [x, x + width] : [x + width, x]
        "M #{base - 0.5},#{y - 0.5} L #{tip - 0.5},#{y + (height / 2.0) - 0.5} L #{base - 0.5},#{y + height - 0.5}"
      end

      def diagonals(falling, x, y, width, height)
        falling.map do |down|
          first, last = down ? [y, y + height] : [y + height, y]
          "M #{x - 0.5},#{first - 0.5} L #{x + width - 0.5},#{last - 0.5}"
        end.join(' ')
      end

      # Returns [x, y, width, height] in whole pixels from the top left corner of the cell.
      def rectangles(character, width, height, light)
        return [[0, 0, width, height]] if SHADES.key?(character)
        return line_rectangles(ARMS[character], width, height, light) if ARMS.key?(character)
        return dash_rectangles(*DASHES[character], width, height, light) if DASHES.key?(character)
        return dot_rectangles(BRAILLE[character], width, height) if BRAILLE.key?(character)

        BLOCKS.fetch(character, []).map do |left, top, right, bottom|
          x = (left * width / 8.0).round
          y = (top * height / 8.0).round
          [x, y, [(right * width / 8.0).round - x, 1].max, [(bottom * height / 8.0).round - y, 1].max]
        end
      end

      def dash_rectangles(count, vertical, weight, width, height, light)
        along, across = vertical ? [height, width] : [width, height]
        thickness = light * weight
        from = middle(across, light) - ((thickness - light) / 2)
        (0..count).map { |index| (index * along / count.to_f).round }.each_cons(2).map do |first, last|
          gap = [((last - first) / 3.0).round, 1].max
          start = first + (gap / 2)
          length = [last - first - gap, 1].max
          vertical ? [from, start, thickness, length] : [start, from, length, thickness]
        end
      end

      def dot_rectangles(dots, width, height)
        size = [(width / 4.0).round, 1].max
        dots.map do |column, row|
          [((((column * 2) + 1) * width / 4.0) - (size / 2.0)).round, ((((row * 2) + 1) * height / 8.0) - (size / 2.0)).round, size, size]
        end
      end

      def arc(character, x, y, width, height, light)
        horizontal, vertical = ARCS.fetch(character)
        center_x = x + middle(width, light) + ((light - 1) / 2.0)
        center_y = y + middle(height, light) + ((light - 1) / 2.0)
        edge_x = (horizontal.positive? ? x + width : x) - 0.5
        edge_y = (vertical.positive? ? y + height : y) - 0.5
        radius = [(edge_x - center_x).abs, (edge_y - center_y).abs].min
        "M #{center_x},#{edge_y} L #{center_x},#{center_y + (vertical * radius)} " \
          "Q #{center_x},#{center_y} #{center_x + (horizontal * radius)},#{center_y} L #{edge_x},#{center_y}"
      end

      # The first pixel of a light line in the middle of the cell.
      def middle(size, light)
        (size - light) / 2
      end

      def line_rectangles(arms, width, height, light)
        arms.each_with_index.flat_map do |weight, direction|
          next [] if weight.zero?

          sides = [arms[(direction + 3) % 4], arms[(direction + 1) % 4]]
          opposite = arms[(direction + 2) % 4]
          arm_strokes(weight, sides, opposite, light).map do |offset, start|
            thickness = weight == 2 ? light * 2 : light
            arm_rectangle(direction, offset, start, thickness, width, height, light)
          end
        end
      end

      # Returns the offset of every stroke of an arm from the middle, and where it starts on the way to the edge.
      # The first side is the one on the left when looking along the arm.
      def arm_strokes(weight, sides, opposite, light)
        gap = (light * 1.5).round
        if weight == 3
          return [-1, 1].map do |side|
            near, far = side.negative? ? sides : sides.reverse
            start = if near == 3 then gap
                    elsif opposite.zero? && far == 3 then -gap
                    else 0
                    end
            [side * gap, start]
          end
        end

        start = if opposite.positive? then 0
                elsif sides == [3, 3] then gap
                elsif sides.include?(3) then -gap
                elsif sides.include?(2) then -(light / 2)
                else 0
                end
        [[0, start]]
      end

      def arm_rectangle(direction, offset, start, thickness, width, height, light)
        vertical = direction.even?
        along, across = vertical ? [height, width] : [width, height]
        forward = [1, 2].include?(direction)
        # Looking along an arm, left is up for "right" and right for "down".
        offset = -offset if [2, 3].include?(direction)
        from = middle(across, light) + offset - ((thickness - light) / 2)
        origin = middle(along, light)
        first, last = forward ? [origin + start, along] : [0, origin + light - start]
        vertical ? [from, first, thickness, last - first] : [first, from, last - first, thickness]
      end
      private_class_method :join, :transpose, :arc, :separator, :diagonals, :dash_rectangles, :dot_rectangles, :line_rectangles, :arm_strokes, :arm_rectangle
    end
  end
end
