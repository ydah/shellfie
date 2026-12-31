# frozen_string_literal: true

require_relative '../errors'

module Shellfie
  module Animation
    # Joins GIF files of the same size, so that parts of a long animation can be made at the same time.
    module GIFFile
      EXTENSION = 0x21
      IMAGE = 0x2C
      TRAILER = 0x3B
      GRAPHIC_CONTROL = 0xF9
      HEADER_BYTES = 13
      DESCRIPTOR_BYTES = 10
      private_constant :EXTENSION, :IMAGE, :TRAILER, :GRAPHIC_CONTROL, :HEADER_BYTES, :DESCRIPTOR_BYTES

      class << self
        def join(paths, output)
          File.open(output, 'wb') do |file|
            file << File.binread(paths.first).delete_suffix(TRAILER.chr)
            paths.drop(1).each { |path| copy_images(File.binread(path), file) }
            file << TRAILER.chr
          end
        end

        private

        # Images without a color table use the one of their file, which differs from the one of the first file.
        def copy_images(data, file)
          flags = data.getbyte(10)
          table = data.byteslice(HEADER_BYTES, table_bytes(flags))
          position = HEADER_BYTES + table.bytesize
          until (kind = data.getbyte(position)) == TRAILER
            raise RenderError.new('ImageMagick wrote an unexpected GIF file', category: :render) unless [EXTENSION, IMAGE].include?(kind)

            start = position
            if kind == EXTENSION
              position = blocks_end(data, start + 2)
              file << data.byteslice(start...position) if data.getbyte(start + 1) == GRAPHIC_CONTROL
            else
              descriptor = data.byteslice(start, DESCRIPTOR_BYTES)
              local = table_bytes(descriptor.getbyte(9))
              descriptor.setbyte(9, descriptor.getbyte(9) | (flags & 0x87)) if local.zero?
              position = blocks_end(data, start + DESCRIPTOR_BYTES + local + 1)
              file << descriptor << (table if local.zero?).to_s << data.byteslice((start + DESCRIPTOR_BYTES)...position)
            end
          end
        end

        def table_bytes(flags)
          (flags & 0x80).zero? ? 0 : 3 * (2 << (flags & 7))
        end

        # Data is in blocks that start with their length, up to an empty one.
        def blocks_end(data, position)
          position += data.getbyte(position) + 1 until data.getbyte(position).to_i.zero?
          position + 1
        end
      end
    end
  end
end
