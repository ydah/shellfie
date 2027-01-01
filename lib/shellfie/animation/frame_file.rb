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

      # Puts raw pixels and the pixels of RGBA files one after another in a square, and repeats the last pixel to fill it.
      def pack(raw, paths, output)
        lengths = [*raw.map { |path| File.size(path) }, *paths.map { |path| size(path).inject(:*) * 4 }]
        width = Math.sqrt(lengths.sum / 4).ceil
        height = (lengths.sum / 4.0 / width).ceil
        File.open(output, 'wb') do |file|
          file << rgba_header(width, height)
          [*raw, *paths].zip(lengths) { |path, length| IO.copy_stream(path, file, length, File.size(path) - length) }
          file << (pixels([*raw, *paths].last, 4) * ((width * height) - (lengths.sum / 4)))
        end
      end
    end
  end
end
