# frozen_string_literal: true

autoload :MiniMagick, 'mini_magick'
require_relative '../errors'
require_relative 'frame_file'

module Shellfie
  module Animation
    # Finds the part of each frame that differs from the frame before it.
    module ChangedRegions
      # ImageMagick keeps every image that it reads.
      MAX_BATCH_PIXELS = 8_000_000
      MAX_BATCH_SIZE = 8
      OPAQUE = /\A(?:...\xFF)*+\z/mn.freeze
      private_constant :MAX_BATCH_PIXELS, :MAX_BATCH_SIZE, :OPAQUE

      class << self
        # Yields batches of frame indexes to run in parallel; returns [width, height, x, y, image] for every frame,
        # or nil when frames cannot be drawn over each other. Images of small regions are files beside the frames.
        def detect(paths, &map)
          width, height = sizes = FrameFile.size(paths.first)
          return unless paths.all? { |path| FrameFile.size(path) == sizes }

          batches = (1...paths.size).each_slice((MAX_BATCH_PIXELS / (width * height)).clamp(1, MAX_BATCH_SIZE)).to_a
          regions = map.call(batches) { |*indexes| compare(paths, indexes, width, height) }
          regions = [[width, height, 0, 0, paths.first], *regions.flatten(1)]
          regions unless regions.include?(nil)
        end

        private

        def compare(paths, indexes, width, height)
          bytes = width * height * 4
          read_frames(paths[(indexes.first - 1)..indexes.last], bytes) do |frames|
            previous = frames.next
            indexes.map do |index|
              current = frames.next
              raise RenderError.new('ImageMagick could not read animation frames', category: :render) unless current&.bytesize == bytes

              area = region(previous, current, width, height)
              previous = current
              area && [*area, image(paths[index], index, current, area, width, height)]
            end
          end
        end

        # Yields an enumerator that reads one frame at a time.
        def read_frames(paths, bytes)
          return yield(paths.lazy.map { |path| FrameFile.pixels(path, bytes) }) if paths.all? { |path| FrameFile.rgba?(path) }

          command = MiniMagick.convert.merge!([*paths, '-depth', '8', 'rgba:-']).command
          IO.popen(command, 'rb', err: File::NULL) { |io| yield(paths.lazy.map { io.read(bytes) }) }
        end

        # Reading a small file is much faster than cropping a whole frame; large ones would fill the disk.
        def image(path, index, pixels, area, frame_width, frame_height)
          width, height, x, y = area
          return "#{path}[#{width}x#{height}+#{x}+#{y}]" if width * height * 4 > frame_width * frame_height

          rows = Array.new(height) { |row| pixels.byteslice((((y + row) * frame_width) + x) * 4, width * 4) }
          File.join(File.dirname(path), format('region_%04d.pam', index)).tap do |file|
            File.binwrite(file, FrameFile.rgba_header(width, height) + rows.join)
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
