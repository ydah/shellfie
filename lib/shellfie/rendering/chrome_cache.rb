# frozen_string_literal: true

require 'tempfile'

module Shellfie
  module Rendering
    class ChromeCache
      def initialize
        @entries = {}
        @mutex = Mutex.new
      end

      def fetch(geometry, transparent:)
        key = cache_key(geometry, transparent)
        @mutex.synchronize do
          next @entries[key].path if @entries.key?(key)

          temp = Tempfile.new(['shellfie-chrome', '.png'], binmode: true)
          temp.close
          yield temp.path
          @entries[key] = temp
          temp.path
        end
      end

      def cleanup
        @entries.each_value do |temp|
          FileUtils.rm_f(temp.path)
          temp.close unless temp.closed?
        end
        @entries.clear
      end

    private

      def cache_key(geometry, transparent)
        [
          transparent,
          geometry.values_at(:canvas_width, :canvas_height, :scaled_width, :scaled_height, :scaled_title_bar, :margin,
                             :shadow, :scaled_radius)
        ]
      end
    end
  end
end
