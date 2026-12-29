# frozen_string_literal: true

require 'tempfile'
require_relative 'image_magick_command_builder'
require_relative 'text_painting'
require_relative 'window_chrome_painting'

module Shellfie
  module Rendering
    class RasterPainter
      include TextPainting
      include WindowChromePainting

      # Windows allows 32,767 characters, and macOS 1 MiB with the environment and pointers.
      MAX_COMMAND_BYTES = Gem.win_platform? ? 30_000 : 262_144
      private_constant :MAX_COMMAND_BYTES

      attr_reader :config, :theme, :font_resolver

      def initialize(config:, theme:, font_resolver:, chrome_cache: nil)
        @config = config
        @theme = theme
        @font_resolver = font_resolver
        @chrome_cache = chrome_cache
      end

      def paint(geometry, output_path, transparent:)
        return write_cached_image(geometry, output_path, transparent: transparent) if @chrome_cache

        write_full_image(geometry, output_path, transparent: transparent)
      end

      # Draws frames in one run, so that ImageMagick starts once and draws the lines they share once.
      def paint_frames(geometries, output_paths, transparent:)
        command = frames_command(geometries, output_paths, transparent: transparent) if geometries.size > 1
        return command.call if command && fits?(command)

        middle = geometries.size / 2
        return paint(geometries.first, output_paths.first, transparent: transparent) if middle.zero?

        [0...middle, middle..].each do |range|
          paint_frames(geometries[range], output_paths[range], transparent: transparent)
        end
      end

    private

      # Returns nil when the frames need different windows or layers.
      def frames_command(geometries, output_paths, transparent:)
        return unless @chrome_cache
        return if geometries.any? { |geometry| clip_content?(geometry) || geometry[:lines].any? { |line| line[:selected] } }

        windows = geometries.map { |geometry| cached_chrome(geometry, transparent: transparent) }.uniq
        return if windows.size > 1

        shared = shared_line_count(geometries)
        ImageMagickCommandBuilder.convert.tap do |convert|
          convert << windows.first
          draw_lines(convert, geometries.first, 0...shared)
          geometries.zip(output_paths) do |geometry, output_path|
            convert.stack do |frame|
              frame << '+clone'
              draw_lines(frame, geometry, shared...geometry[:lines].size)
              trim_image(frame)
              frame.write output_path
            end
            convert << '+delete'
          end
          convert << 'null:'
        end
      end

      def shared_line_count(geometries)
        first, *others = geometries.map { |geometry| geometry[:lines] }
        (0...first.size).find { |index| others.any? { |lines| lines[index] != first[index] } } || first.size
      end

      def cached_chrome(geometry, transparent:)
        @chrome_cache.fetch(geometry, transparent: transparent) do |path|
          write_chrome_image(geometry, path, transparent: transparent)
        end
      end

      def write_full_image(geometry, output_path, transparent:)
        return write_direct_image(geometry, output_path, transparent: transparent) unless clip_content?(geometry)

        with_temp_png do |base_path|
          with_temp_png do |content_path|
            write_chrome_image(geometry, base_path, transparent: transparent)
            write_content_layer(geometry, content_path)
            composite_layers(base_path, content_path, output_path)
          end
        end
      end

      def write_direct_image(geometry, output_path, transparent:)
        command = ImageMagickCommandBuilder.convert
        ImageMagickCommandBuilder.canvas(
          command,
          width: geometry[:canvas_width],
          height: geometry[:canvas_height],
          background: canvas_background(transparent)
        )
        draw_chrome(command, geometry, transparent: transparent)
        draw_content(command, geometry)
        finish_image(command, output_path)
        return command.call if fits?(command)

        with_temp_png do |base_path|
          write_chrome_image(geometry, base_path, transparent: transparent)
          write_cached_direct_image(base_path, geometry, output_path)
        end
      end

      def fits?(command)
        command.command.sum { |argument| argument.bytesize + 1 } <= MAX_COMMAND_BYTES
      end

      def write_cached_image(geometry, output_path, transparent:)
        base_path = cached_chrome(geometry, transparent: transparent)
        return write_cached_direct_image(base_path, geometry, output_path) unless clip_content?(geometry)

        with_temp_png do |content_path|
          write_content_layer(geometry, content_path)
          composite_layers(base_path, content_path, output_path)
        end
      end

      def write_cached_direct_image(base_path, geometry, output_path)
        write_lines(base_path, geometry, 0...geometry[:lines].size) { |convert| finish_image(convert, output_path) }
      end

      # Draws the lines in as many runs as their commands need.
      def write_lines(base_path, geometry, indexes, &finish)
        command = ImageMagickCommandBuilder.convert
        command << base_path
        draw_selected_backgrounds(command, geometry, content_origin_y(geometry)) if indexes.begin.zero?
        draw_lines(command, geometry, indexes)
        finish.call(command)
        return command.call if indexes.size < 2 || fits?(command)

        middle = indexes.begin + (indexes.size / 2)
        with_temp_png do |path|
          write_lines(base_path, geometry, indexes.begin...middle) { |convert| ImageMagickCommandBuilder.output_layer(convert, path) }
          write_lines(path, geometry, middle...indexes.end, &finish)
        end
      end

      def write_chrome_image(geometry, output_path, transparent:)
        ImageMagickCommandBuilder.convert do |convert|
          ImageMagickCommandBuilder.canvas(
            convert,
            width: geometry[:canvas_width],
            height: geometry[:canvas_height],
            background: canvas_background(transparent)
          )
          draw_chrome(convert, geometry, transparent: transparent)
          ImageMagickCommandBuilder.output_layer(convert, output_path)
        end
      end

      def write_content_layer(geometry, output_path)
        ImageMagickCommandBuilder.convert do |convert|
          ImageMagickCommandBuilder.canvas(
            convert,
            width: geometry[:canvas_width],
            height: geometry[:canvas_height],
            background: 'xc:transparent'
          )
          ImageMagickCommandBuilder.region(convert, **content_region(geometry))
          draw_content(convert, geometry)
          ImageMagickCommandBuilder.clear_region(convert)
          ImageMagickCommandBuilder.output_layer(convert, output_path)
        end
      end

      def composite_layers(base_path, content_path, output_path)
        ImageMagickCommandBuilder.convert do |convert|
          convert << base_path
          convert << content_path
          ImageMagickCommandBuilder.composite_over(convert)
          finish_image(convert, output_path)
        end
      end

      def draw_chrome(convert, geometry, transparent:)
        draw_shadow(convert, geometry) if geometry[:shadow]
        draw_window(convert, geometry, transparent: transparent)
        draw_title_bar(convert, geometry) unless config.headless
      end

      def finish_image(convert, output_path)
        trim_image(convert)
        ImageMagickCommandBuilder.output(convert, output_path)
      end

      def trim_image(convert)
        return unless config.window[:trim]

        convert.trim
        convert << '+repage'
      end

      def canvas_background(transparent)
        gradient = config.window[:background_gradient]
        return 'xc:transparent' if transparent
        return "gradient:#{gradient[0]}-#{gradient[1]}" if gradient.is_a?(Array) && gradient.size == 2

        "xc:#{theme.colors[:background]}"
      end

      def clip_content?(geometry)
        geometry[:scroll_offset].to_f.positive?
      end

      def content_region(geometry)
        {
          x: geometry[:margin] + geometry[:scaled_padding],
          y: geometry[:margin] + geometry[:scaled_title_bar] + geometry[:scaled_padding],
          width: [geometry[:scaled_width] - (geometry[:scaled_padding] * 2), 1].max,
          height: [geometry[:scaled_height] - geometry[:scaled_title_bar] - (geometry[:scaled_padding] * 2), 1].max
        }
      end

      def with_temp_png
        file = Tempfile.new(['shellfie-layer', '.png'])
        path = file.path
        file.close
        yield path
      ensure
        File.delete(path) if path && File.exist?(path)
      end
    end
  end
end
