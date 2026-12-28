# frozen_string_literal: true

require 'cgi/escape'
require_relative '../terminal/text_metrics'

module Shellfie
  module Rendering
    class SVGRenderer
      def initialize(config:, theme:)
        @config = config
        @theme = theme
      end

      def render(geometry, output_path, transparent: false)
        File.binwrite(output_path, to_svg(geometry, transparent: transparent))
      end

      def to_svg(geometry, transparent: false)
        document(geometry, content(geometry), transparent: transparent)
      end

      # Stacks every frame in one strip and steps it past the content clip, so a single CSS animation plays everything.
      def animated_svg(frames, loop_count: nil, transparent: false)
        geometry = frames.last[:geometry]
        pitch = content_height(geometry) + (geometry[:scaled_line_height] * 2)
        lines = {}
        strip = frames.each_with_index.map { |frame, index| frame_svg(frame[:geometry], index * pitch, lines) }
        definitions = lines.map { |markup, id| %(<g id="#{id}">#{markup}</g>) }
        body = <<~SVG.chomp
          <defs>
          #{definitions.join("\n")}
          </defs>
          <style>#{animation_css(frames, pitch, loop_count)}</style>
          <g clip-path="url(#content-clip)"><g class="frames">
          #{strip.join("\n")}
          </g></g>
        SVG
        document(geometry, body, transparent: transparent)
      end

      private

      attr_reader :config, :theme

      def frame_svg(geometry, offset, lines)
        top = content_y(geometry) + offset - (geometry[:scroll_offset] * geometry[:scaled_line_height]).round
        geometry[:lines].each_with_index.filter_map do |line, index|
          markup = line_svg(line, geometry, 0)
          next if markup.empty?

          id = lines[markup] ||= "l#{lines.size}"
          %(<use href="##{id}" y="#{top + (index * geometry[:scaled_line_height])}"/>)
        end.join
      end

      def animation_css(frames, pitch, loop_count)
        total = [frames.sum { |frame| frame[:delay] }, 1].max.to_f
        elapsed = 0.0
        steps = frames.each_with_index.map do |frame, index|
          percent = (elapsed / total * 100).round(4)
          elapsed += frame[:delay]
          "#{percent}% { transform: translateY(#{-index * pitch}px); }"
        end
        last = "translateY(#{-(frames.size - 1) * pitch}px)"
        "@keyframes shellfie-frames { #{steps.join(' ')} 100% { transform: #{last}; } } " \
          ".frames { transform: #{last}; animation: shellfie-frames #{(total / 1_000).round(3)}s step-end " \
          "#{loop_count || 'infinite'} both; } " \
          '@media (prefers-reduced-motion: reduce) { .frames { animation: none; } }'
      end

      def document(geometry, body, transparent:)
        <<~SVG
          <?xml version="1.0" encoding="UTF-8"?>
          <svg xmlns="http://www.w3.org/2000/svg" width="#{geometry[:canvas_width]}" height="#{geometry[:canvas_height]}" viewBox="0 0 #{geometry[:canvas_width]} #{geometry[:canvas_height]}" role="img" aria-labelledby="shellfie-title shellfie-description">
            <title id="shellfie-title">#{escape(config.title)}</title>
            <desc id="shellfie-description">Terminal session rendered by Shellfie</desc>
            #{definitions(geometry)}
            #{canvas(geometry, transparent)}
            #{window(geometry)}
            #{title_bar(geometry) unless config.headless}
            #{body}
          </svg>
        SVG
      end

      def definitions(geometry)
        gradient = config.window[:background_gradient]
        gradient_definition = if gradient
                                <<~SVG
                                  <linearGradient id="background" x1="0" y1="0" x2="0" y2="1">
                                    <stop offset="0" stop-color="#{escape(gradient[0])}"/>
                                    <stop offset="1" stop-color="#{escape(gradient[1])}"/>
                                  </linearGradient>
                                SVG
                              end
        shadow = theme.window_decoration[:shadow]
        shadow_definition = if geometry[:shadow]
                              <<~SVG
                                <filter id="shadow" x="-50%" y="-50%" width="200%" height="200%">
                                  <feDropShadow dx="#{shadow[:offset_x] * geometry[:scale]}" dy="#{shadow[:offset_y] * geometry[:scale]}" stdDeviation="#{shadow[:blur] * geometry[:scale] / 2.0}" flood-color="#{escape(shadow[:color])}"/>
                                </filter>
                              SVG
                            end
        <<~SVG
          <defs>
            <style>@keyframes shellfie-blink { 50% { opacity: 0; } } .blink { animation: shellfie-blink 1s step-end infinite; } @media (prefers-reduced-motion: reduce) { .blink { animation: none; } }</style>
            #{gradient_definition}
            #{shadow_definition}
            <clipPath id="content-clip"><rect x="#{content_x(geometry)}" y="#{content_y(geometry)}" width="#{content_width(geometry)}" height="#{content_height(geometry)}"/></clipPath>
          </defs>
        SVG
      end

      def canvas(_geometry, transparent)
        return '' if transparent

        fill = config.window[:background_gradient] ? 'url(#background)' : theme.colors[:background]
        %(<rect width="100%" height="100%" fill="#{escape(fill)}"/>)
      end

      def window(geometry)
        attrs = [
          %(x="#{geometry[:margin]}"), %(y="#{geometry[:margin]}"), %(width="#{geometry[:scaled_width]}"),
          %(height="#{geometry[:scaled_height]}"), %(rx="#{geometry[:scaled_radius]}"),
          %(fill="#{escape(theme.colors[:background])}"), %(fill-opacity="#{config.window[:opacity]}")
        ]
        attrs << %(stroke="#{escape(theme.colors[:border])}") if theme.colors[:border]
        attrs << %(filter="url(#shadow)") if geometry[:shadow]
        "<rect #{attrs.join(' ')}/>"
      end

      def title_bar(geometry)
        margin = geometry[:margin]
        width = geometry[:scaled_width]
        height = geometry[:scaled_title_bar]
        radius = geometry[:scaled_radius]
        separator = theme.colors[:title_bar_border]
        <<~SVG
          <g>
            <path d="M #{margin + radius} #{margin} H #{margin + width - radius} Q #{margin + width} #{margin} #{margin + width} #{margin + radius} V #{margin + height} H #{margin} V #{margin + radius} Q #{margin} #{margin} #{margin + radius} #{margin} Z" fill="#{escape(theme.colors[:title_bar])}"/>
            #{%(<line x1="#{margin}" y1="#{margin + height}" x2="#{margin + width}" y2="#{margin + height}" stroke="#{escape(separator)}"/>) if separator}
            #{buttons(geometry)}
            #{title(geometry)}
          </g>
        SVG
      end

      def buttons(geometry)
        return windows_buttons(geometry) if theme.button_style == :icons

        scale = geometry[:scale]
        size = theme.window_decoration[:button_size] * scale
        spacing = (theme.window_decoration[:button_spacing] + theme.window_decoration[:button_size]) * scale
        y = geometry[:margin] + (geometry[:scaled_title_bar] / 2)
        start_x = theme.buttons_position == :left ? geometry[:margin] + (16 * scale) : geometry[:margin] + geometry[:scaled_width] - (16 * scale) - (size * 2) - (spacing * 2)
        theme.button_colors.each_with_index.map do |color, index|
          %(<circle cx="#{start_x + (index * spacing)}" cy="#{y}" r="#{size / 2.0}" fill="#{escape(color)}" stroke="rgba(0,0,0,0.18)"/>)
        end.join("\n")
      end

      def windows_buttons(geometry)
        scale = geometry[:scale]
        button_width = (theme.window_decoration[:button_width] || 46) * scale
        start_x = geometry[:margin] + geometry[:scaled_width] - (button_width * 3)
        y = geometry[:margin] + (geometry[:scaled_title_bar] / 2)
        size = 5 * scale
        color = escape(theme.colors[:title_text])
        [
          %(<line x1="#{start_x + (button_width / 2) - size}" y1="#{y}" x2="#{start_x + (button_width / 2) + size}" y2="#{y}" stroke="#{color}"/>),
          %(<rect x="#{start_x + (button_width * 1.5) - size}" y="#{y - size}" width="#{size * 2}" height="#{size * 2}" fill="none" stroke="#{color}"/>),
          %(<path d="M #{start_x + (button_width * 2.5) - size} #{y - size} L #{start_x + (button_width * 2.5) + size} #{y + size} M #{start_x + (button_width * 2.5) + size} #{y - size} L #{start_x + (button_width * 2.5) - size} #{y + size}" stroke="#{color}"/>)
        ].join("\n")
      end

      def title(geometry)
        font_size = geometry[:scaled_font_size]
        text = escape(config.title)
        x = geometry[:margin] + (geometry[:scaled_width] / 2)
        y = geometry[:margin] + (geometry[:scaled_title_bar] / 2) + (font_size * 0.35)
        anchor = 'middle'
        if theme.title_alignment == :left
          x = geometry[:margin] + (16 * geometry[:scale])
          anchor = 'start'
        elsif theme.title_alignment == :right
          x = geometry[:margin] + geometry[:scaled_width] - (16 * geometry[:scale])
          anchor = 'end'
        end
        %(<text x="#{x}" y="#{y}" text-anchor="#{anchor}" #{font_attributes(geometry[:font_config],
                                                                            font_size)} fill="#{escape(theme.colors[:title_text])}">#{text}</text>)
      end

      def content(geometry)
        y = content_y(geometry) - (geometry[:scroll_offset] * geometry[:scaled_line_height]).round
        lines = geometry[:lines].each_with_index.map do |line, index|
          line_svg(line, geometry, y + (index * geometry[:scaled_line_height]))
        end
        %(<g clip-path="url(#content-clip)">#{lines.join("\n")}</g>)
      end

      def line_svg(line, geometry, top)
        selected = if line[:selected]
                     %(<rect x="#{content_x(geometry)}" y="#{top}" width="#{content_width(geometry)}" height="#{geometry[:scaled_line_height]}" fill="#{escape(theme.colors[:selection])}"/>)
                   end
        cells = 0
        segments = line[:segments].map do |segment|
          x = cell_x(cells, geometry)
          cells += Terminal::TextMetrics.cell_width(segment.text, ambiguous_width: geometry[:ambiguous_width])
          segment_svg(segment, x, top, (cell_x(cells, geometry) - x).round(2), geometry)
        end
        [selected, *segments].compact.join("\n")
      end

      def segment_svg(segment, x, top, width, geometry)
        foreground, background = segment_colors(segment)
        [
          segment_background(background, x, top, width, geometry),
          segment_text(segment, foreground, x, top, geometry)
        ].compact.join("\n")
      end

      def segment_colors(segment)
        foreground = segment.foreground ? theme.color_for(segment.foreground) : theme.colors[:foreground]
        background = segment.background ? theme.color_for(segment.background) : nil
        return [foreground, background] unless segment.reverse

        [background || theme.colors[:background], foreground]
      end

      def segment_background(color, x, top, width, geometry)
        return unless color

        %(<rect x="#{x}" y="#{top}" width="#{width}" height="#{geometry[:scaled_line_height]}" fill="#{escape(color)}"/>)
      end

      def segment_text(segment, foreground, x, top, geometry)
        attributes = [font_attributes(geometry[:font_config], geometry[:scaled_font_size], segment)]
        attributes << %(fill="#{escape(foreground)}")
        attributes.concat(segment_text_attributes(segment))
        runs = text_runs(segment.text, x, geometry)
        position, body = if runs.size == 1
                           ["#{runs.first.first} ", runs.first.last]
                         else
                           ['', runs.map { |placement, run| "<tspan #{placement}>#{run}</tspan>" }.join]
                         end
        text = %(<text #{position}y="#{top + geometry[:scaled_font_size]}" xml:space="preserve" #{attributes.join(' ')}>#{body}</text>)
        segment.link ? %(<a href="#{escape(segment.link)}">#{text}</a>) : text
      end

      # Pins runs to the cell grid so columns stay aligned whichever monospace font the viewer has.
      def text_runs(text, x, geometry)
        cells = 0
        Terminal::TextMetrics.graphemes(text).chunk_while { |left, right| narrow?(left, geometry) && narrow?(right, geometry) }.map do |run|
          left = (x + (cells * geometry[:scaled_font_size] * 0.6)).round(2)
          width = run.sum { |grapheme| Terminal::TextMetrics.grapheme_width(grapheme, ambiguous_width: geometry[:ambiguous_width]) }
          cells += width
          fit = %( textLength="#{(width * geometry[:scaled_font_size] * 0.6).round(2)}") if run.size > 1
          [%(x="#{left}"#{fit}), escape(run.join)]
        end
      end

      def narrow?(grapheme, geometry)
        Terminal::TextMetrics.grapheme_width(grapheme, ambiguous_width: geometry[:ambiguous_width]) < 2
      end

      def cell_x(cells, geometry)
        (content_x(geometry) + (cells * geometry[:scaled_font_size] * 0.6)).round(2)
      end

      def segment_text_attributes(segment)
        attributes = []
        attributes << %(fill-opacity="0") if segment.conceal
        attributes << %(fill-opacity="0.6") if segment.dim && !segment.conceal
        attributes << %(class="blink") if segment.blink
        decorations = segment_decorations(segment)
        attributes << %(text-decoration="#{decorations.join(' ')}") unless decorations.empty?

        underline_style = segment.underline_style == :curly ? :wavy : segment.underline_style
        attributes << %(text-decoration-style="#{underline_style}") if underline_style && underline_style != :single
        if segment.underline_color
          attributes << %(text-decoration-color="#{escape(theme.color_for(segment.underline_color))}")
        end
        attributes
      end

      def segment_decorations(segment)
        decorations = []
        decorations << 'underline' if segment.underline
        decorations << 'line-through' if segment.strikethrough
        decorations << 'overline' if segment.overline
        decorations
      end

      def font_attributes(font, size, segment = nil)
        family = [font[:family], font[:fallback_family], font[:emoji_family], 'monospace'].compact.join(', ')
        attrs = [%(font-family="#{escape(family)}"), %(font-size="#{size}")]
        attrs << %(font-weight="700") if segment&.bold
        attrs << %(font-style="italic") if segment&.italic
        attrs.join(' ')
      end

      def content_x(geometry)
        geometry[:margin] + geometry[:scaled_padding]
      end

      def content_y(geometry)
        geometry[:margin] + geometry[:scaled_title_bar] + geometry[:scaled_padding]
      end

      def content_width(geometry)
        [geometry[:scaled_width] - (geometry[:scaled_padding] * 2), 1].max
      end

      def content_height(geometry)
        [geometry[:scaled_height] - geometry[:scaled_title_bar] - (geometry[:scaled_padding] * 2), 1].max
      end

      def escape(value)
        CGI.escapeHTML(value.to_s)
      end
    end
  end
end
