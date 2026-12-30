# frozen_string_literal: true

require 'tempfile'
require_relative 'frame_file'
require_relative '../rendering/image_magick_command_builder'

module Shellfie
  module Animation
    class GIFPalette
      SAMPLED_FRAMES = 4
      private_constant :SAMPLED_FRAMES

      def initialize(config:, theme:, command_builder: Rendering::ImageMagickCommandBuilder)
        @config = config
        @theme = theme
        @command_builder = command_builder
        @temporary_files = []
      end

      def apply(convert, images: [], regions: nil)
        convert.dither(dither_mode)

        case @config.animation[:palette]
        when 'global'
          apply_global_palette(convert, images, regions)
        when 'theme'
          apply_theme_palette(convert)
        else
          convert.colors color_count
        end
      end

      def cleanup
        @temporary_files.each { |file| file.close! if file.respond_to?(:close!) }
        @temporary_files.clear
      end

    private

      def apply_global_palette(convert, images, regions)
        palette_path = write_global_palette(images, regions)
        return convert.colors(color_count) unless palette_path

        convert.remap palette_path
      end

      def apply_theme_palette(convert)
        palette_path = write_theme_palette
        convert.remap palette_path if palette_path
        convert.colors(theme_color_count)
      end

      def write_global_palette(images, regions)
        return nil if images.empty?

        path = palette_path
        packed, others = Array(regions).partition { |region| region.last.end_with?('.pam') && FrameFile.rgba?(region.last) }
        @command_builder.convert do |convert|
          sampled_images(images, regions).each { |image| convert << image[:path] }
          convert << pack(packed.map(&:last), regions.first.first) if packed.any?
          others.each { |region| @command_builder.region_image(convert, region, canvas: regions.first) }
          @command_builder.binary_alpha(convert)
          convert << '+repage'
          convert.append
          convert << '+dither'
          # The default of 5 merges colors that are close, even when all of them would fit.
          convert.treedepth 6
          convert.colors color_count
          convert.unique_colors
          @command_builder.output(convert, path, format: 'png')
        end
        path
      end

      # Appending small images one by one would pad each of them to the width of a frame.
      def pack(paths, frame_width)
        width = [frame_width, Math.sqrt(paths.sum { |path| FrameFile.size(path).inject(:*) }).ceil].max
        palette_path('.pam').tap { |path| FrameFile.pack(paths, path, width) }
      end

      # Changed regions hold every color; whole frames keep the weight of colors that stay on screen.
      def sampled_images(images, regions)
        return images if regions.nil? || images.size <= SAMPLED_FRAMES

        Array.new(SAMPLED_FRAMES) { |index| images[index * (images.size - 1) / (SAMPLED_FRAMES - 1)] }
      end

      def write_theme_palette
        colors = theme_colors.first(color_count)
        return nil if colors.empty?

        path = palette_path
        @command_builder.convert do |convert|
          @command_builder.canvas(convert, width: colors.size, height: 1, background: 'xc:transparent')
          colors.each_with_index do |color, index|
            convert.fill color
            @command_builder.point(convert, index, 0)
          end
          @command_builder.output(convert, path, format: 'png')
        end
        path
      end

      def palette_path(extension = '.png')
        file = Tempfile.new(['shellfie-palette', extension])
        @temporary_files << file
        file.close
        file.path
      end

      def dither_mode
        @config.animation[:dither] ? 'FloydSteinberg' : 'None'
      end

      def theme_color_count
        [[theme_colors.size, [16, color_count].min].max, color_count].min
      end

      def theme_colors
        @theme_colors ||= [
          @theme.colors.values,
          @theme.button_colors,
          @theme.window_decoration.dig(:shadow, :color),
          @theme.window_decoration[:border]
        ].flatten.compact.uniq
      end

      def color_count
        @config.animation[:gif_colors]
      end
    end
  end
end
