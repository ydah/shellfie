# frozen_string_literal: true

require_relative 'box_drawing'
require_relative 'image_magick_command_builder'
require_relative '../terminal/text_metrics'

module Shellfie
  module Rendering
    module TextPainting
      def draw_content(convert, geometry)
        draw_selected_backgrounds(convert, geometry, content_origin_y(geometry))
        draw_lines(convert, geometry, 0...geometry[:lines].size)
      end

      def draw_lines(convert, geometry, indexes)
        content_y = content_origin_y(geometry)
        indexes.each do |index|
          line = geometry[:lines][index]
          top = content_y + (index * geometry[:scaled_line_height])
          baseline = top + geometry[:scaled_font_size]
          x = geometry[:margin] + geometry[:scaled_padding]

          draw_line_segments(convert, line[:segments], x, baseline, geometry)
        end
      end

      def draw_line_segments(convert, segments, x, baseline, geometry)
        positioned_segments = position_segments(segments, x, baseline, geometry)
        draw_segment_backgrounds(convert, positioned_segments)
        draw_positioned_segments(convert, positioned_segments, geometry)
      end

      def position_segments(segments, x, baseline, geometry)
        cells = 0
        cell_width = geometry[:scaled_font_size] * 0.6
        segments.each_with_object([]) do |segment, result|
          text = segment.text.to_s
          next if text.empty?

          start = cells
          current_x = x + (cells * cell_width).round
          cells += Terminal::TextMetrics.cell_width(text, ambiguous_width: geometry[:ambiguous_width])
          width = x + (cells * cell_width).round - current_x
          top = baseline - geometry[:scaled_font_size]
          foreground, background = segment_colors(segment)
          result << {
            segment: segment,
            text: text,
            x: current_x,
            start: start,
            width: width,
            top: top,
            bottom: top + geometry[:scaled_line_height],
            foreground: foreground,
            background: background
          }
        end
      end

      def draw_segment_backgrounds(convert, positioned_segments)
        positioned_segments
          .select { |item| item[:background] }
          .group_by { |item| item[:background] }
          .each do |background, items|
            convert.fill background
            ImageMagickCommandBuilder.rectangles(
              convert,
              items.map { |item| { x1: item[:x], y1: item[:top], x2: item[:x] + item[:width] - 1, y2: item[:bottom] - 1 } }
            )
          end
      end

      def draw_positioned_segments(convert, positioned_segments, geometry)
        positioned_segments.each do |item|
          unless item[:segment].conceal
            draw_text(
              convert,
              item[:text],
              item[:x],
              item[:top],
              item[:foreground],
              geometry[:scaled_font_size],
              geometry[:font_config],
              bold: item[:segment].bold,
              italic: item[:segment].italic,
              cell: { start: item[:start], height: geometry[:scaled_line_height] }
            )
          end
          draw_text_decoration(
            convert,
            item[:segment],
            item[:x],
            item[:width],
            item[:top] + geometry[:scaled_font_size],
            geometry
          )
        end
      end

      def segment_colors(segment)
        foreground = segment.foreground ? theme.color_for(segment.foreground) : theme.colors[:foreground]
        background = segment.background ? theme.color_for(segment.background) : nil

        foreground, background = background || theme.colors[:background], foreground if segment.reverse

        foreground = color_with_opacity(foreground, 0.6, true) if segment.dim
        [foreground, background]
      end

      def draw_text(convert, text, x, y, color, font_size, font_config, bold: false, italic: false, cell: nil)
        convert << '+gravity'
        convert.fill color
        bold_font = font_resolver.resolve_bold(font_config, italic: italic) if bold
        # An outline makes the glyphs of other fonts bold.
        convert.stroke(bold ? color : 'none')
        convert.strokewidth(font_size / 28.0) if bold
        font = bold_font || font_resolver.resolve(font_config, italic: italic)
        slant = italic && font == font_resolver.resolve(font_config, italic: false) ? 12 : 0
        convert.pointsize font_size
        primary = font_resolver.file_for(font)
        runs = glyph_runs(escape_text(text), font, font_config, shapes: !cell.nil?)
        shapes, runs = runs.partition { |run| run[:shape] }
        join_glyphs(runs, font_size).each do |run|
          left = x + (run[:cells] * font_size * 0.6).round
          convert.stroke(run[:font] ? color : 'none') if bold_font
          if run[:font].nil?
            draw_primary_run(convert, run[:text], left, y + font_size, font, primary, font_size, slant)
          elsif run[:font].color?
            draw_color_glyph(convert, run, left, y, font_size)
          else
            inset = run[:width] == 2 ? (font_size * 0.1).round : 0
            convert.font run[:font].path
            advance = drawn_advance(run[:font], font_size, run[:text][0])
            convert.kerning(run[:text].length > 1 ? ((run[:width] * font_size * 0.6) - advance).round(3) : 0)
            annotate(convert, run[:text], left + inset, y + font_size, font_size, slant)
          end
        end
        convert.stroke 'none'
        draw_shapes(convert, shapes, x, y, color, font_size, cell) if shapes.any?
      end

      # Groups text the primary font can draw; every fallback glyph stands alone so it lands on its own cell.
      def glyph_runs(text, font, font_config, shapes: false)
        return [{ text: text, cells: 0, font: nil }] if text.ascii_only?

        cells = 0
        Terminal::TextMetrics.graphemes(text).each_with_object([]) do |grapheme, runs|
          width = Terminal::TextMetrics.cell_width(grapheme, ambiguous_width: config.window[:ambiguous_width])
          if shapes && BoxDrawing.shape?(grapheme)
            runs << { text: grapheme, cells: cells, width: width, shape: true, joinable: false }
            cells += width
            next
          end
          glyph_font = font_resolver.glyph_font(grapheme, font, font_config)
          if width == 1 && glyph_font.nil? && runs.last&.fetch(:joinable)
            runs.last[:text] += grapheme
          else
            runs << { text: grapheme, cells: cells, font: glyph_font, width: width, joinable: width == 1 && glyph_font.nil? }
          end
          cells += width
        end
      end

      # Joins neighbouring fallback glyphs that advance alike, because ImageMagick loads the font for every text it draws.
      def join_glyphs(runs, font_size)
        runs.chunk_while { |left, right| joins?(left, right, font_size) }.map do |glyphs|
          glyphs.one? ? glyphs.first : glyphs.first.merge(text: glyphs.map { |glyph| glyph[:text] }.join)
        end
      end

      def joins?(left, right, font_size)
        font = left[:font]
        font && font == right[:font] && !font.color? && left[:width] == right[:width] &&
          left[:cells] + left[:width] == right[:cells] && left[:text].length == 1 && right[:text].length == 1 &&
          drawn_advance(font, font_size, left[:text]) == drawn_advance(font, font_size, right[:text])
      end

      # Cells are placed from the start of the line, so that shapes meet across segments and lines.
      def draw_shapes(convert, shapes, x, y, color, font_size, cell)
        left = ->(cells) { x + ((cell[:start] + cells) * font_size * 0.6).round - (cell[:start] * font_size * 0.6).round }
        light = BoxDrawing.light_width(font_size)
        cells = shapes.map do |run|
          from = left.call(run[:cells])
          { text: run[:text], x: from, y: y, width: left.call(run[:cells] + run[:width]) - from, height: cell[:height] }
        end
        convert.fill color
        BoxDrawing.fills(cells, light).each do |opacity, rectangles|
          ImageMagickCommandBuilder.pixel_rectangles(convert, rectangles, opacity: opacity)
        end
        BoxDrawing.triangles(cells).each { |path| ImageMagickCommandBuilder.path(convert, path) }
        draw_strokes(convert, BoxDrawing.strokes(cells, light), color, light)
      end

      def draw_strokes(convert, paths, color, light)
        return if paths.empty?

        convert.fill 'none'
        convert.stroke color
        convert.strokewidth light
        paths.each { |path| ImageMagickCommandBuilder.path(convert, path) }
        convert.stroke 'none'
      end

      def draw_primary_run(convert, text, x, baseline, font, primary, font_size, slant)
        convert.font font if font
        convert.kerning(primary ? ((font_size * 0.6) - drawn_advance(primary, font_size)).round(3) : 0)
        annotate(convert, text, x, baseline, font_size, slant)
      end

      # ImageMagick rounds advances to whole pixels, except in its Windows builds.
      # ponytail: assumes the official builds; measure a rendered label if others differ.
      def drawn_advance(font, font_size, character = 'M')
        advance = font.advance(character) * font_size
        Gem.win_platform? ? advance : advance.round
      end

      # ImageMagick trims leading spaces, expands %-escapes, backslashes, and entities, and reads "@path" from disk.
      def annotate(convert, text, x, baseline, font_size, slant)
        visible = text.sub(/\A +/, '')
        return if visible.empty?

        left = x + ((text.length - visible.length) * font_size * 0.6).round
        literal = visible.gsub(/[\\%]/) { |character| character * 2 }.gsub(/&(?=(?:lt|gt|amp);)/, '&amp;').sub(/\A@/, '\\@')
        convert.annotate format('0x%d%+d%+d', slant, left, baseline), literal
      end

      def draw_color_glyph(convert, run, x, y, font_size)
        size = [font_size, (run[:width] * font_size * 0.6).round].min
        inset = ((run[:width] * font_size * 0.6) - size) / 2
        ImageMagickCommandBuilder.image(
          convert, (x + inset).round, y + ((font_size * 1.1) - size).round, size, run[:font].bitmap_path(run[:text], size)
        )
      end

      def draw_text_decoration(convert, segment, x, width, baseline, geometry)
        return if segment.conceal
        return unless segment.underline || segment.strikethrough || segment.overline

        line_width = [(geometry[:scaled_font_size] / 12.0).ceil, 1].max
        decoration_color = segment.underline_color ? theme.color_for(segment.underline_color) : segment_colors(segment).first
        # ImageMagick also draws a thin line in the fill color.
        convert.fill 'none'
        convert.stroke decoration_color
        convert.strokewidth line_width

        if segment.underline
          y = baseline + (geometry[:scaled_font_size] * 0.12).ceil
          dash = { dotted: [line_width, line_width * 2], dashed: [line_width * 3, line_width * 2] }[segment.underline_style]
          if segment.underline_style == :curly
            convert.strokewidth [line_width / 2.0, 1].max
            ImageMagickCommandBuilder.wave(convert, x, y + (line_width / 2.0), width, line_width)
            convert.strokewidth line_width
          else
            ImageMagickCommandBuilder.line(convert, x, y, x + width, y, dash: dash)
          end
          if segment.underline_style == :double
            ImageMagickCommandBuilder.line(convert, x, y + (line_width * 2), x + width,
                                           y + (line_width * 2))
          end
        end
        if segment.strikethrough
          y = baseline - (geometry[:scaled_font_size] * 0.35).ceil
          ImageMagickCommandBuilder.line(convert, x, y, x + width, y)
        end
        if segment.overline
          y = baseline - geometry[:scaled_font_size]
          ImageMagickCommandBuilder.line(convert, x, y, x + width, y)
        end

        convert.stroke 'none'
      end

      def draw_selected_backgrounds(convert, geometry, content_y)
        rectangles = geometry[:lines].each_with_index.with_object([]) do |(line, index), result|
          next unless line[:selected]

          x = geometry[:margin] + geometry[:scaled_padding]
          top = content_y + (index * geometry[:scaled_line_height])
          result << {
            x1: x,
            y1: top,
            x2: x + geometry[:scaled_width] - (geometry[:scaled_padding] * 2) - 1,
            y2: top + geometry[:scaled_line_height] - 1
          }
        end
        return if rectangles.empty?

        convert.fill theme.colors[:selection]
        ImageMagickCommandBuilder.rectangles(convert, rectangles)
      end

      def content_origin_y(geometry)
        base_y = geometry[:margin] + geometry[:scaled_title_bar] + geometry[:scaled_padding]
        base_y - (geometry[:scroll_offset].to_f * geometry[:scaled_line_height]).round
      end

      def color_with_opacity(color, opacity, allow_rgba)
        return color unless allow_rgba && opacity < 1.0

        if color.to_s.match?(/\A#[0-9a-fA-F]{6}\z/)
          r = color[1, 2].to_i(16)
          g = color[3, 2].to_i(16)
          b = color[5, 2].to_i(16)
          "rgba(#{r},#{g},#{b},#{opacity})"
        else
          color
        end
      end

      def escape_text(text)
        text.to_s
            .encode('UTF-8', invalid: :replace, undef: :replace, replace: '?')
            .gsub(/[\u0000-\u001f\u007f]/, ' ')
      end
    end
  end
end
