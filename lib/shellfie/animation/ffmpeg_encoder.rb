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
        durations = images.map { |image| [image[:delay].to_f, minimum_delay].max / 1_000.0 / playback_speed }
        images.zip(durations) do |image, duration|
          list.puts file_line(image)
          list.puts 'option framerate 1000' if format == 'apng'
          list.puts "duration #{duration}"
        end
        list.puts file_line(images.last) unless format == 'apng'
        list.close

        filters = ["fps=#{framerate}"]
        codec = case format
                when 'mp4'
                  filters.concat(even_size(images.first[:path]))
                  %w[-c:v libx264 -pix_fmt yuv420p -movflags +faststart]
                when 'webm'
                  filters.concat(even_size(images.first[:path]))
                  %w[-c:v libvpx-vp9 -pix_fmt yuva420p -row-mt 1 -cpu-used 2]
                when 'apng'
                  filters = ['format=rgba']
                  options = ['-plays', (loop_count || (loop ? 0 : 1)).to_s]
                  options.push('-pred', apng_prediction) if apng_prediction
                  options.push('-final_delay', durations.last.round(3).to_s, '-f', 'apng')
                else raise RenderError, "Unsupported ffmpeg format: #{format}"
                end
        # APNG frames have their own delays, so none has to be repeated.
        timing = format == 'apng' ? %w[-fps_mode passthrough -enc_time_base 1:1000] : ['-fps_mode', 'cfr', '-t', durations.sum.to_s]
        timing.push('-vf', filters.join(','))
        _stdout, stderr, status = Open3.capture3(command, '-y', '-f', 'concat', '-safe', '0', '-i', list.path,
                                                 *timing, *codec, output_path)
        raise RenderError, "ffmpeg encode failed: #{stderr}" unless status.success?

        output_path
      ensure
        list&.close!
      end

      def self.file_line(image)
        "file '#{image[:path].gsub("'") { "'\\''" }}'"
      end

      # Video needs even sizes; repeats the last column or row, because plain padding shows as a black line.
      def self.even_size(path)
        width, height = FrameFile.size(path)
        return [] if width.even? && height.even?

        ['format=gbrap', 'pad=ceil(iw/2)*2:ceil(ih/2)*2', "fillborders=right=#{width % 2}:bottom=#{height % 2}:mode=smear"]
      end
      private_class_method :file_line, :even_size
    end
  end
end
