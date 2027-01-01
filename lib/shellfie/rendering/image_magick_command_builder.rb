# frozen_string_literal: true

autoload :MiniMagick, 'mini_magick'

module Shellfie
  module Rendering
    class ImageMagickCommandBuilder
      # Leaves out settings that already have the value, because they make up most of the command for long text.
      module Settings
        %i[fill stroke strokewidth pointsize font kerning].each do |name|
          define_method(name) do |value|
            @settings ||= {}
            return self if @settings[name] == value.to_s

            @settings[name] = value.to_s
            super(value)
          end
        end
      end

      class << self
        def convert
          command = MiniMagick.convert.extend(Settings)
          return command unless block_given?

          yield command
          command.call
        end

        def canvas(convert, width:, height:, background:)
          convert.size "#{width}x#{height}"
          convert << background
        end

        # Linux distributions limit the size of images and the memory for them.
        def render_error(error, action)
          limit = error.message[/width or height exceeds limit|cache resources exhausted/]
          message = if limit
                      "ImageMagick is not allowed to make an image of this size (#{limit}); use SVG, a smaller scale, or less " \
                        'output, or raise the limits in its policy.xml'
                    else
                      "ImageMagick #{action} failed: #{error.message}"
                    end
          RenderError.new(message, category: :render)
        end

        # Shadows and gradients have more precise colors, which would become a 16-bit file several times as large.
        def output(convert, path, format: nil)
          convert.depth 8
          convert << output_path(path, format: format || File.extname(path).delete_prefix('.'))
        end

        # A layer without colors would become a grayscale file and turn everything drawn on it gray.
        def output_layer(convert, path)
          convert.define 'png:compression-level=1'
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

        # Fills [x, y, width, height] pixels as one shape, so that translucent colors do not add up where they overlap.
        def pixel_rectangles(convert, rectangles, opacity: nil)
          # Edges near the middle of the outer pixels fill them without touching the pixels beside them.
          path = rectangles.map do |x, y, width, height|
            "M #{x - 0.05},#{y - 0.05} h #{width - 0.9} v #{height - 0.9} h #{0.9 - width} z"
          end.join(' ')
          draw(convert, "#{"fill-opacity #{opacity} " if opacity}fill-rule nonzero path '#{path}'")
        end

        def path(convert, data)
          draw(convert, "path '#{data}'")
        end

        def circle(convert, center_x, center_y, radius)
          draw(convert, "circle #{center_x},#{center_y} #{center_x + radius},#{center_y}")
        end

        def image(convert, x, y, size, path)
          draw(convert, "image SrcOver #{x},#{y} #{size},#{size} '#{path}'")
        end

        # Adds the image of a [width, height, x, y, image] region, placed on a canvas of the given size.
        def region_image(convert, region, canvas:)
          _width, _height, x, y, image = region
          convert.stack do |stack|
            stack << image
            stack.repage "#{canvas[0]}x#{canvas[1]}+#{x}+#{y}"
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
