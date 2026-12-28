# frozen_string_literal: true

require 'open3'
require 'tempfile'
require_relative '../errors'

module Shellfie
  module Animation
    class FFmpegEncoder
      def self.encode(images, output_path, format:, command:, framerate:, playback_speed:, loop:, loop_count: nil,
                      apng_prediction: nil)
        list = Tempfile.new(['shellfie-frames', '.txt'])
        minimum_delay = 1_000.0 / framerate
        images.each do |image|
          list.puts "file '#{image[:path].gsub("'", "'\\''")}'"
          list.puts "duration #{[image[:delay].to_f, minimum_delay].max / 1_000.0 / playback_speed}"
        end
        list.puts "file '#{images.last[:path].gsub("'", "'\\''")}'"
        list.close

        total_duration = images.sum { |image| [image[:delay].to_f, minimum_delay].max } / 1_000.0 / playback_speed
        filters = ["fps=#{framerate}"]
        codec = case format
                when 'mp4'
                  filters << 'pad=ceil(iw/2)*2:ceil(ih/2)*2'
                  %w[-c:v libx264 -pix_fmt yuv420p -movflags +faststart]
                when 'webm'
                  filters << 'pad=ceil(iw/2)*2:ceil(ih/2)*2'
                  %w[-c:v libvpx-vp9 -pix_fmt yuva420p -row-mt 1 -cpu-used 2]
                when 'apng'
                  filters << 'format=rgba'
                  options = ['-plays', (loop_count || (loop ? 0 : 1)).to_s]
                  options.push('-pred', apng_prediction) if apng_prediction
                  options.push('-f', 'apng')
                else raise RenderError, "Unsupported ffmpeg format: #{format}"
                end
        timing = ['-vf', filters.join(','), '-fps_mode', 'cfr', '-t', total_duration.to_s]
        _stdout, stderr, status = Open3.capture3(command, '-y', '-f', 'concat', '-safe', '0', '-i', list.path,
                                                 *timing, *codec, output_path)
        raise RenderError, "ffmpeg encode failed: #{stderr}" unless status.success?

        output_path
      ensure
        list&.close!
      end
    end
  end
end
