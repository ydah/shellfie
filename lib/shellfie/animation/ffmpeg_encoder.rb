# frozen_string_literal: true

require 'open3'
require 'tempfile'
require_relative '../errors'
require_relative 'frame_file'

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
                  filters.concat(even_size(images.first[:path]))
                  %w[-c:v libx264 -pix_fmt yuv420p -movflags +faststart]
                when 'webm'
                  filters.concat(even_size(images.first[:path]))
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

      # Video needs even sizes; repeats the last column or row, because plain padding shows as a black line.
      def self.even_size(path)
        width, height = FrameFile.size(path)
        return [] if width.even? && height.even?

        ['format=gbrap', 'pad=ceil(iw/2)*2:ceil(ih/2)*2', "fillborders=right=#{width % 2}:bottom=#{height % 2}:mode=smear"]
      end
      private_class_method :even_size
    end
  end
end
