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
    end
  end
end
