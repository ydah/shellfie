# frozen_string_literal: true

require_relative '../terminal/text_metrics'

module Shellfie
  module Rendering
    module TitleLayout
      # The title shortened to fit beside the window buttons, its left edge, and its width.
      def title_layout(geometry)
        font_size = geometry[:scaled_font_size]
        inset = (12 * geometry[:scale]).to_i
        group_width = button_group_width(geometry)
        reserve_left = theme.buttons_position == :left ? group_width + (32 * geometry[:scale]).to_i : inset
        reserve_right = theme.buttons_position == :right ? group_width + inset : inset
        title = fit_text(config.title.to_s, geometry[:scaled_width] - reserve_left - reserve_right, font_size)
        width = Terminal::TextMetrics.pixel_width(title, font_size, ambiguous_width: config.window[:ambiguous_width])
        min_x = geometry[:margin] + reserve_left
        max_x = geometry[:margin] + geometry[:scaled_width] - reserve_right - width
        centered_x = geometry[:margin] + ((geometry[:scaled_width] - width) / 2)
        [title, title_x(min_x, max_x, centered_x), width]
      end

      def title_x(min_x, max_x, centered_x)
        case theme.title_alignment
        when :left
          min_x
        when :right
          max_x
        else
          [[centered_x, min_x].max, max_x].min
        end
      end

      def button_group_width(geometry)
        scale = geometry[:scale]
        if theme.button_style == :icons
          ((theme.window_decoration[:button_width] || 46) * 3 * scale).to_i
        else
          size = theme.window_decoration[:button_size]
          spacing = theme.window_decoration[:button_spacing]
          (((size * 3) + (spacing * 2)) * scale).to_i
        end
      end

      def fit_text(text, max_width, font_size)
        return '' if max_width <= 0
        return text if Terminal::TextMetrics.pixel_width(text, font_size,
                                               ambiguous_width: config.window[:ambiguous_width]) <= max_width

        max_cells = [(max_width / (font_size * 0.6)).floor - 3, 0].max
        "#{Terminal::TextMetrics.take_cells(text, max_cells, ambiguous_width: config.window[:ambiguous_width])}..."
      end
    end
  end
end
