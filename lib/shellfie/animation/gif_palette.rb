# frozen_string_literal: true

require 'tempfile'
require_relative 'frame_file'
require_relative '../rendering/image_magick_command_builder'

module Shellfie
  module Animation
    class GIFPalette
      SAMPLED_FRAMES = 4
      MAX_SAMPLED_PIXELS = 8_000_000
      SAMPLE_BATCH_SIZE = 8
      private_constant :SAMPLED_FRAMES, :MAX_SAMPLED_PIXELS, :SAMPLE_BATCH_SIZE

      # Yields batches of images to `map`, which can work on them in parallel.
      def initialize(config:, theme:, command_builder: Rendering::ImageMagickCommandBuilder, map: nil)
        @config = config
        @theme = theme
        @command_builder = command_builder
        @map = map || ->(batches, &block) { batches.map { |batch| block.call(*batch) } }
        @temporary_files = []
      end

      # Chooses the colors once, before several threads apply them.
      def prepare(images:, regions:)
        @global_palette ||= write_global_palette(images, regions) if @config.animation[:palette] == 'global'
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
        palette_path = prepare(images: images, regions: regions)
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
        packed = pack(images, regions)
        @command_builder.convert do |convert|
          convert << packed
          @command_builder.binary_alpha(convert)
          convert << '+dither'
          # The default of 5 merges colors that are close, even when all of them would fit.
          convert.treedepth 6
          convert.colors color_count
          convert.unique_colors
          @command_builder.output(convert, path, format: 'png')
        end
        path
      end

      # Images share a number of pixels, because output that scrolls changes almost every pixel of every frame.
      def sample_step(region, regions)
        (region[0] * region[1] / (MAX_SAMPLED_PIXELS / regions.size.to_f)).ceil.clamp(1, region[0])
      end

      # Keeps every row and takes other columns from every region, so that thin lines are not missed.
      def region_sample(convert, region, step, index)
        convert.stack do |stack|
          stack << region.last
          next if step == 1

          stack.define "sample:offset=#{((index % step) + 0.5) * 100 / step}x50"
          stack.sample "#{(region[0] / step.to_f).ceil}x#{region[1]}!"
        end
      end

      # Puts the pixels in one image. ImageMagick would pad images of different sizes when it appends them, and its
      # default settings on Debian reject images that are wider or higher than 16,000 pixels.
      def pack(images, regions)
        whole, sampled = Array(regions).partition do |region|
          sample_step(region, regions) == 1 && region.last.end_with?('.pam') && FrameFile.rgba?(region.last)
        end
        frames = sampled_images(images, regions).map { |image| [*FrameFile.size(image[:path]), 0, 0, image[:path]] }
        samples = [frames, sampled].zip([frames, regions]).flat_map do |group, all|
          group.each_with_index.map { |region, index| [region, sample_step(region, all), index] }
        end
        batches = samples.each_slice(SAMPLE_BATCH_SIZE).map { |batch| [batch, palette_path('.rgba')] }
        @map.call(batches) do |batch, path|
          @command_builder.convert do |convert|
            batch.each { |region, step, index| region_sample(convert, region, step, index) }
            @command_builder.output(convert, path, format: 'rgba')
          end
        end
        palette_path('.pam').tap { |path| FrameFile.pack(batches.map(&:last), whole.map(&:last), path) }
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
