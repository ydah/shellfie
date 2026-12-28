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
        # Yields batches of frame indexes to run in parallel; returns [width, height, x, y] for every frame,
        # or nil when frames cannot be drawn over each other.
        def detect(paths, &map)
          width, height = sizes = png_size(paths.first)
          return unless paths.all? { |path| png_size(path) == sizes }

          batches = (1...paths.size).each_slice(BATCH_SIZE).to_a
          regions = map.call(batches) { |*indexes| compare(paths[(indexes.first - 1)..indexes.last], width, height) }
          regions = [[width, height, 0, 0], *regions.flatten(1)]
          regions unless regions.include?(nil)
        end

        private

        def png_size(path)
          File.binread(path, 8, 16).unpack('N2')
        end

        def compare(paths, width, height)
          command = MiniMagick.convert.merge!([*paths, '-depth', '8', 'rgba:-']).command
          IO.popen(command, 'rb', err: File::NULL) do |io|
            previous = io.read(width * height * 4)
            paths.drop(1).map do
              current = io.read(width * height * 4)
              raise RenderError.new('ImageMagick could not read animation frames', category: :render) unless current

              region(previous, current, width, height).tap { previous = current }
            end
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
