# frozen_string_literal: true

require 'mini_magick'

module Shellfie
  module Rendering
    class ImageMagickCommandBuilder
      class << self
        def convert(&block)
          MiniMagick.convert(&block)
        end

        def canvas(convert, width:, height:, background:)
          convert.size "#{width}x#{height}"
          convert << background
        end

        def output(convert, path, format: nil)
          convert << output_path(path, format: format || File.extname(path).delete_prefix('.'))
        end

        # A layer without colors would become a grayscale file and turn everything drawn on it gray.
        def output_layer(convert, path)
          convert << "png32:#{path}"
        end

        def output_path(path, format:)
          format == 'apng' ? "apng:#{path}" : path
        end

        def draw(convert, command)
          convert.draw command
        end

        def rectangle(convert, x1, y1, x2, y2)
          draw(convert, "rectangle #{x1},#{y1} #{x2},#{y2}")
        end

        def rectangles(convert, rectangles)
          return if rectangles.empty?

          draw(convert, rectangles.map do |rect|
            "rectangle #{rect[:x1]},#{rect[:y1]} #{rect[:x2]},#{rect[:y2]}"
          end.join(' '))
        end

        def round_rectangle(convert, x1, y1, x2, y2, radius)
          draw(convert, "roundrectangle #{x1},#{y1} #{x2},#{y2} #{radius},#{radius}")
        end

        def line(convert, x1, y1, x2, y2, dash: nil)
          draw(convert, "#{"stroke-dasharray #{dash.join(' ')} " if dash}line #{x1},#{y1} #{x2},#{y2}")
        end

        # Draws whole half waves of about twice the height, so that the wave ends with the text.
        def wave(convert, x, y, width, height)
          count = [(width / (height * 2.0)).round, 1].max
          step = width.fdiv(count).round(3)
          draw(convert, "path 'M #{x},#{y} q #{step / 2},#{-height * 2} #{step},0#{" t #{step},0" * (count - 1)}'")
        end

        def lines(convert, lines)
          return if lines.empty?

          draw(convert, lines.map { |line| "line #{line[:x1]},#{line[:y1]} #{line[:x2]},#{line[:y2]}" }.join(' '))
        end

        def circle(convert, center_x, center_y, radius)
          draw(convert, "circle #{center_x},#{center_y} #{center_x + radius},#{center_y}")
        end

        def image(convert, x, y, size, path)
          draw(convert, "image SrcOver #{x},#{y} #{size},#{size} '#{path}'")
        end

        # Adds the [width, height, x, y] region of a file, placed on a canvas of the given size.
        def cropped_image(convert, path, region, canvas:)
          width, height, x, y = region
          convert.stack do |image|
            image << "#{path}[#{width}x#{height}+#{x}+#{y}]"
            image.repage "#{canvas[0]}x#{canvas[1]}+#{x}+#{y}"
          end
        end

        # GIF pixels are either opaque or clear; colors have to be chosen after that is decided.
        def binary_alpha(convert)
          convert.merge!(%w[-channel A -threshold 50% +channel])
        end

        def point(convert, x, y)
          draw(convert, "point #{x},#{y}")
        end

        def region(convert, x:, y:, width:, height:)
          convert.region "#{width}x#{height}+#{x}+#{y}"
        end

        def clear_region(convert)
          convert << '+region'
        end

        def composite_over(convert)
          convert.compose 'over'
          convert.composite
        end
      end
    end
  end
end
