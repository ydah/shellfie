# frozen_string_literal: true

module Shellfie
  module Animation
    # Rendered frames: PNG, or PAM, which holds plain pixels and is several times faster to write and read.
    module FrameFile
      RAW_HEADER = /\AP7\nWIDTH (\d+)\nHEIGHT (\d+)\n/n.freeze
      RGBA_HEADER = /#{RAW_HEADER}DEPTH 4\nMAXVAL 255\n/n.freeze
      private_constant :RAW_HEADER, :RGBA_HEADER

      module_function

      def size(path)
        header = File.binread(path, 100)
        header.match(RAW_HEADER)&.captures&.map(&:to_i) || header[16, 8].unpack('N2')
      end

      # ImageMagick stores frames without colors with fewer channels.
      def rgba?(path)
        File.binread(path, 100).match?(RGBA_HEADER)
      end

      def pixels(path, bytes)
        File.binread(path, bytes, File.size(path) - bytes)
      end

      def rgba_header(width, height)
        "P7\nWIDTH #{width}\nHEIGHT #{height}\nDEPTH 4\nMAXVAL 255\nTUPLTYPE RGB_ALPHA\nENDHDR\n"
      end

      # Puts the pixels of RGBA files one after another in rows, and repeats the last pixel to fill the last row.
      def pack(paths, output, width)
        counts = paths.map { |path| size(path).inject(:*) }
        height = (counts.sum / width.to_f).ceil
        File.open(output, 'wb') do |file|
          file << rgba_header(width, height)
          paths.zip(counts) { |path, count| IO.copy_stream(path, file, count * 4, File.size(path) - (count * 4)) }
          file << (pixels(paths.last, 4) * ((width * height) - counts.sum))
        end
      end
    end
  end
end
