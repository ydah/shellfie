# frozen_string_literal: true

require 'mini_magick'
require_relative '../errors'

module Shellfie
  module Animation
    # Finds the part of each frame that differs from the frame before it.
    module ChangedRegions
      BATCH_SIZE = 8
      OPAQUE = /\A(?:...\xFF)*+\z/mn.freeze
      private_constant :BATCH_SIZE, :OPAQUE

      class << self
        # Yields batches of frame indexes to run in parallel; returns [width, height, x, y, image] for every frame,
        # or nil when frames cannot be drawn over each other. Images of small regions are files beside the frames.
        def detect(paths, &map)
          width, height = sizes = png_size(paths.first)
          return unless paths.all? { |path| png_size(path) == sizes }

          batches = (1...paths.size).each_slice(BATCH_SIZE).to_a
          regions = map.call(batches) { |*indexes| compare(paths, indexes, width, height) }
          regions = [[width, height, 0, 0, paths.first], *regions.flatten(1)]
          regions unless regions.include?(nil)
        end

        private

        def png_size(path)
          File.binread(path, 8, 16).unpack('N2')
        end

        def compare(paths, indexes, width, height)
          command = MiniMagick.convert.merge!([*paths[(indexes.first - 1)..indexes.last], '-depth', '8', 'rgba:-']).command
          IO.popen(command, 'rb', err: File::NULL) do |io|
            previous = io.read(width * height * 4)
            indexes.map do |index|
              current = io.read(width * height * 4)
              raise RenderError.new('ImageMagick could not read animation frames', category: :render) unless current

              area = region(previous, current, width, height)
              previous = current
              area && [*area, image(paths[index], index, current, area, width, height)]
            end
          end
        end

        # Reading a small file is much faster than cropping a whole frame; large ones would fill the disk.
        def image(path, index, pixels, area, frame_width, frame_height)
          width, height, x, y = area
          return "#{path}[#{width}x#{height}+#{x}+#{y}]" if width * height * 4 > frame_width * frame_height

          rows = Array.new(height) { |row| pixels.byteslice((((y + row) * frame_width) + x) * 4, width * 4) }
          File.join(File.dirname(path), format('region_%04d.pam', index)).tap do |file|
            File.binwrite(file, "P7\nWIDTH #{width}\nHEIGHT #{height}\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n#{rows.join}")
          end
        end

        def region(previous, current, width, height)
          stride = width * 4
          rows = (0...height).filter_map do |y|
            pair = [previous.byteslice(y * stride, stride), current.byteslice(y * stride, stride)]
            [y, *pair] unless pair.first == pair.last
          end
          return [1, 1, 0, 0] if rows.empty?

          left = rows.map { |_y, before, after| common_pixels(width) { |bytes| before.byteslice(0, bytes) == after.byteslice(0, bytes) } }.min
          right = rows.map { |_y, before, after| common_pixels(width) { |bytes| before.byteslice(-bytes, bytes) == after.byteslice(-bytes, bytes) } }.min
          columns = width - left - right
          # Drawing over the previous frame cannot make its pixels transparent again.
          return unless rows.all? { |_y, _before, after| after.byteslice(left * 4, columns * 4).match?(OPAQUE) }

          [columns, rows.last.first - rows.first.first + 1, left, rows.first.first]
        end

        def common_pixels(width)
          (1..width).bsearch { |pixels| !yield(pixels * 4) } - 1
        end
      end
    end
  end
end
