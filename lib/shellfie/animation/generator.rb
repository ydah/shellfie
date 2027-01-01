# frozen_string_literal: true

autoload :MiniMagick, 'mini_magick'
require 'etc'
require 'fileutils'
require 'json'
require 'tmpdir'
require_relative 'frame_builder'
require_relative '../dependency_checker'
require_relative '../rendering/format_resolver'
require_relative 'ffmpeg_encoder'
require_relative 'gif_file'
require_relative 'gif_palette'
require_relative 'webp_file'
require_relative 'changed_regions'
require_relative '../rendering/image_magick_command_builder'
require_relative '../output_writer'
require_relative '../rendering/chrome_cache'
require_relative '../renderer'
require_relative '../rendering/html_renderer'
require_relative '../rendering/svg_renderer'

module Shellfie
  module Animation
    class Generator
      FRAME_SLOTS = SizedQueue.new(Etc.nprocessors)
      VECTOR_FORMATS = %w[svg html].freeze
      # Frames drawn by one ImageMagick process.
      MAX_FRAME_BATCH = 8
      # Plain pixels are faster than PNG, but take 4 bytes each on the disk.
      MAX_RAW_BYTES = 512 * 1024 * 1024
      # ImageMagick keeps every image that it reads, with about 16 bytes for each pixel.
      MAX_GIF_BATCH_PIXELS = 4_000_000
      MAX_GIF_DELAY = 65_535
      MAX_WEBP_BATCH_PIXELS = 8_000_000
      VIDEO_FORMATS = %w[mp4 webm].freeze
      # Videos repeat every frame until the next one, which takes much less time than drawing frames.
      VIDEO_FRAMES_PER_RENDER_FRAME = 10
      private_constant :FRAME_SLOTS, :MAX_FRAME_BATCH, :MAX_RAW_BYTES, :MAX_GIF_BATCH_PIXELS, :MAX_GIF_DELAY, :MAX_WEBP_BATCH_PIXELS,
                       :VIDEO_FORMATS, :VIDEO_FRAMES_PER_RENDER_FRAME

      attr_reader :config, :theme

      def initialize(config)
        @config = config
        @renderer = Renderer.new(config)
        @theme = @renderer.theme
        @frame_builder = FrameBuilder.new(config)
      end

      def generate(output_path, scale: 1, shadow: true, transparent: false, format: nil, io: nil)
        extension = Rendering::FormatResolver.resolve(output_path, explicit: format, default: 'gif')
        if VECTOR_FORMATS.include?(extension)
          return write_vector(output_path, extension, scale: scale, shadow: shadow, transparent: transparent, io: io)
        end

        ensure_dependencies

        images = []
        chrome_cache = Rendering::ChromeCache.new
        begin
          frames = prepared_frames(scale: scale, shadow: shadow)
          validate_video_frame_count(frames) if VIDEO_FORMATS.include?(extension)
          DependencyChecker.configure_mini_magick(timeout: 30 + frames.size)
          raw = extension != 'png-sequence' && raw_bytes(frames, scale: scale, shadow: shadow) <= MAX_RAW_BYTES
          images = render_frames(frames, scale: scale, shadow: shadow, transparent: transparent,
                                         chrome_cache: chrome_cache, extension: raw ? 'pam' : 'png')
          write_animation(images, output_path, extension, io: io)
        ensure
          cleanup_temp_files(images)
          chrome_cache.cleanup
        end
      rescue MiniMagick::Error => e
        raise Rendering::ImageMagickCommandBuilder.render_error(e, 'animation render')
      end

      private

      def ensure_dependencies
        DependencyChecker.configure_mini_magick
        DependencyChecker.ensure_imagemagick
      end

      def animation_frames
        @frame_builder.build
      end

      def cursor_text
        @frame_builder.cursor_text
      end

      def prepared_frames(scale:, shadow:)
        frames = playback_frames(coalesce_frames(animation_frames))
        validate_frame_limit(frames)
        validate_workload(frames, scale: scale, shadow: shadow)
        warn_frame_count(frames)
        frames
      end

      def write_vector(output_path, extension, scale:, shadow:, transparent:, io:)
        frames = playback_frames(coalesce_frames(animation_frames))
        validate_frame_limit(frames)
        visible_lines = fixed_visible_lines(frames)
        frames = frames.map do |frame|
          { geometry: renderer_for(frame, visible_lines).layout(scale: scale, shadow: shadow),
            delay: frame[:delay] / config.animation[:playback_speed] }
        end
        options = { loop_count: animation_loop_count.nonzero?, transparent: transparent }
        OutputWriter.write(output_path, extension: extension, io: io) do |temporary_path|
          if extension == 'svg'
            File.binwrite(temporary_path, Rendering::SVGRenderer.new(config: config, theme: theme).animated_svg(frames, **options))
          else
            Rendering::HTMLRenderer.new(config: config, theme: theme).render_animation(frames, temporary_path, **options)
          end
        end
      end

      def write_animation(images, output_path, extension, io:)
        return write_png_sequence(images, output_path) if extension == 'png-sequence'

        OutputWriter.write(output_path, extension: extension, io: io) do |temporary_path|
          combine_to_animation(images, temporary_path, format: extension)
        end
      end

      def render_frames(frames, scale:, shadow:, transparent:, chrome_cache:, extension: 'png')
        temp_dir = Dir.mktmpdir('shellfie')
        complete = false
        visible_lines = fixed_visible_lines(frames)

        images = frames.each_with_index.map do |frame, idx|
          { path: File.join(temp_dir, "frame_#{format('%04d', idx)}.#{extension}"), delay: frame[:delay] }
        end
        batch_size = (frames.size / FRAME_SLOTS.max.to_f).ceil.clamp(1, MAX_FRAME_BATCH)
        map_in_threads(frames.zip(images).each_slice(batch_size)) do |*batch|
          renderers = batch.map { |frame, _image| renderer_for(frame, visible_lines, chrome_cache: chrome_cache) }
          layouts = renderers.map { |renderer| renderer.layout(scale: scale, shadow: shadow) }
          renderers.first.render_layouts(layouts, batch.map { |_frame, image| image[:path] }, transparent: transparent)
        end

        complete = true
        images
      ensure
        FileUtils.rm_rf(temp_dir) if temp_dir && !complete
      end

      # FRAME_SLOTS bounds ImageMagick processes across every generator, including `generate --jobs`.
      def map_in_threads(items)
        queue = Queue.new
        items.each_with_index { |item, index| queue << [item, index] }
        results = Array.new(queue.size)
        queue.close
        threads = Array.new([results.size, FRAME_SLOTS.max].min) do
          Thread.new do
            Thread.current.report_on_exception = false
            while (item, index = queue.pop)
              results[index] = in_frame_slot { yield(*item) }
            end
          end
        end
        threads.each(&:value)
        results
      ensure
        threads&.each(&:kill)&.each do |thread|
          thread.join
        rescue StandardError
          nil # The error of a stopped thread must not replace the one that ends the command, such as an interrupt.
        end
      end

      def in_frame_slot
        FRAME_SLOTS.push(true)
        begin
          yield
        ensure
          FRAME_SLOTS.pop
        end
      end

      def renderer_for(frame, visible_lines, chrome_cache: nil)
        overrides = { visible_lines: visible_lines }.merge(frame[:window] || {})
        Renderer.new(frame_config_for(frame[:lines], window_overrides: overrides), chrome_cache: chrome_cache)
      end

      def frame_config_for(lines, window_overrides: {})
        Config.new(
          theme: config.theme,
          window_theme: config.window_theme,
          color_scheme: config.color_scheme,
          colors: config.colors,
          window_decoration: config.window_decoration,
          title: config.title,
          window: config.window.merge(window_overrides),
          font: config.font,
          lines: lines,
          animation: config.animation,
          cursor: config.cursor,
          limits: config.limits,
          headless: config.headless
        )
      end

      def combine_to_animation(images, output_path, format:)
        return encode_video(images, output_path, format) if %w[mp4 webm apng].include?(format)

        entries = animation_entries(images)
        return combine_to_webp(entries, output_path) if format == 'webp'

        entries = split_long_delays(entries) if format == 'gif'
        regions = changed_regions(entries) if format == 'gif'
        palette = GIFPalette.new(config: config, theme: theme, map: method(:map_in_threads)) if format == 'gif'
        write = lambda do |indexes, path|
          write_images(entries, indexes, path, format: format, palette: palette, regions: regions)
        end
        batches = regions ? gif_batches(regions) : [entries.each_index]
        return write.call(batches.first, output_path) if batches.size == 1

        palette.prepare(images: entries.map(&:last), regions: regions)
        parts = batches.each_index.map { |index| File.join(File.dirname(images.first[:path]), "part_#{index}.gif") }
        map_in_threads(batches.zip(parts), &write)
        GIFFile.join(parts, output_path)
      ensure
        palette&.cleanup
      end

      def gif_batches(regions)
        pixels = 0
        first, second, *others = regions.each_index.group_by do |index|
          width, height = regions[config.animation[:gif_optimize] ? index : 0]
          (pixels += width * height) / MAX_GIF_BATCH_PIXELS
        end.values
        # The first file has the loop count, which ImageMagick only writes for several images.
        second && first.size == 1 ? [first + second, *others] : [first, second, *others].compact
      end

      def combine_to_webp(entries, output_path)
        write = ->(indexes, path) { write_images(entries, indexes, path, format: 'webp') }
        sizes = entries.map { |_delay, image| FrameFile.size(image[:path]) }.uniq
        batch_size = [MAX_WEBP_BATCH_PIXELS / sizes.first.inject(:*), 2].max
        return write.call(entries.each_index, output_path) if sizes.size > 1 || entries.size <= batch_size

        # Every part after the first one repeats the last image of the part before it.
        batches = entries.each_index.each_slice(batch_size).map { |indexes| ([indexes.first - 1, 0].max..indexes.last) }
        parts = batches.each_with_index.map do |indexes, index|
          [File.join(File.dirname(entries.first.last[:path]), "part_#{index}.webp"), indexes.drop(1).sum { |entry| entries[entry].first } * 10]
        end
        map_in_threads(batches.zip(parts.map(&:first)), &write)
        write.call(entries.each_index, output_path) unless WebPFile.join(parts, output_path)
      end

      def write_images(entries, indexes, output_path, format:, palette: nil, regions: nil)
        Rendering::ImageMagickCommandBuilder.convert do |convert|
          convert.dispose(regions ? 'none' : 'background') if format == 'gif'
          convert.loop animation_loop_count

          indexes.each do |index|
            delay, img = entries[index]
            convert.delay delay
            if regions && config.animation[:gif_optimize]
              Rendering::ImageMagickCommandBuilder.region_image(convert, regions[index], canvas: regions.first)
            else
              convert << img[:path]
            end
          end

          Rendering::ImageMagickCommandBuilder.binary_alpha(convert) if format == 'gif'
          configure_animation_format(convert, format, images: entries.map(&:last), palette: palette, regions: regions)
          Rendering::ImageMagickCommandBuilder.output(convert, output_path, format: format)
        end
      end

      def changed_regions(entries)
        ChangedRegions.detect(entries.map { |_delay, image| image[:path] }) { |batches, &compare| map_in_threads(batches, &compare) }
      end

      def encode_video(images, output_path, format)
        DependencyChecker.ensure_ffmpeg
        FFmpegEncoder.encode(
          images,
          output_path,
          format: format,
          command: DependencyChecker.ffmpeg_path,
          framerate: config.animation[:framerate],
          playback_speed: config.animation[:playback_speed],
          loop: config.animation[:loop],
          loop_count: config.animation[:loop_count],
          apng_prediction: config.animation[:apng_prediction]
        )
      end

      def configure_animation_format(convert, format, images:, palette:, regions: nil)
        case format
        when 'gif'
          palette.apply(convert, images: images, regions: regions)
          convert.layers 'optimize' if config.animation[:gif_optimize] && !regions
        when 'webp'
          lossless = config.animation[:webp_lossless]
          convert.define "webp:lossless=#{lossless}"
          # More effort hardly shrinks lossless frames, but halves the size of lossy ones.
          convert.define "webp:method=#{config.animation[:webp_method] || (lossless ? 1 : 4)}"
          convert.define "webp:near-lossless=#{config.animation[:webp_near_lossless]}"
          convert.quality config.animation[:webp_quality]
        end
      end

      def animation_loop_count
        config.animation[:loop_count] || (config.animation[:loop] ? 0 : 1)
      end

      def cleanup_temp_files(images)
        temp_dir = File.dirname(images.first[:path]) if images.any?
        FileUtils.rm_rf(temp_dir) if temp_dir && Dir.exist?(temp_dir)
      end

      def write_png_sequence(images, output_path)
        if Dir.exist?(output_path) && !replaceable_sequence_directory?(output_path)
          raise FileSystemError, "Refusing to replace a non-Shellfie directory: #{output_path}"
        end

        parent = File.dirname(File.expand_path(output_path))
        FileUtils.mkdir_p(parent)
        temporary = Dir.mktmpdir('.shellfie-sequence-', parent)
        frames = images.each_with_index.map do |image, index|
          filename = "frame_#{format('%04d', index)}.png"
          FileUtils.cp(image[:path], File.join(temporary, filename))
          { file: filename, delay_ms: image[:delay] / config.animation[:playback_speed] }
        end
        File.write(File.join(temporary, 'timeline.json'), JSON.pretty_generate(version: 1, frames: frames))
        File.chmod(0o777 & ~File.umask, temporary)
        backup = "#{temporary}-previous"
        File.rename(output_path, backup) if File.exist?(output_path)
        File.rename(temporary, output_path)
        FileUtils.rm_rf(backup)
        output_path
      rescue StandardError
        File.rename(backup, output_path) if backup && File.exist?(backup) && !File.exist?(output_path)
        raise
      ensure
        FileUtils.rm_rf(temporary) if temporary && Dir.exist?(temporary)
        FileUtils.rm_rf(backup) if backup && File.exist?(backup)
      end

      def replaceable_sequence_directory?(path)
        entries = Dir.children(path)
        return true if entries.empty?
        return false unless entries.include?('timeline.json')

        entries.all? { |entry| entry == 'timeline.json' || entry.match?(/\Aframe_\d{4}\.png\z/) }
      end

      def animation_delays(images)
        elapsed = 0.0
        emitted = 0
        images.map do |image|
          elapsed += image[:delay] / config.animation[:playback_speed]
          target = [(elapsed / 10.0).round, emitted + 1].max
          (target - emitted).tap { emitted = target }
        end
      end

      def animation_entries(images)
        target_ticks = [(images.sum { |image| image[:delay] } / config.animation[:playback_speed] / 10.0).round, 1].max
        return animation_delays(images).zip(images) if target_ticks >= images.size

        elapsed = 0.0
        ends = images.map { |image| elapsed += image[:delay] / config.animation[:playback_speed] }
        indexes = (1..target_ticks).map do |tick|
          ends.index { |finish| finish >= tick * 10 } || (images.size - 1)
        end
        indexes[-1] = images.size - 1
        indexes.chunk(&:itself).map { |index, ticks| [ticks.size, images[index]] }
      end

      # GIF frames last up to 65,535 hundredths of a second, so longer ones repeat.
      def split_long_delays(entries)
        entries.flat_map do |delay, image|
          Array.new(delay / MAX_GIF_DELAY) { [MAX_GIF_DELAY, image] } + [[delay % MAX_GIF_DELAY, image]].reject { |rest, _image| rest.zero? }
        end
      end

      def warn_frame_count(frames)
        max_frames = config.animation[:max_frames]
        return unless max_frames && frames.size > max_frames

        warn "Warning: animation will generate #{frames.size} frames (max_frames is #{max_frames})"
      end

      def validate_frame_limit(frames)
        return if frames.size <= config.limits[:max_render_frames]

        raise ResourceLimitError,
              "Animation would generate #{frames.size} frames (max #{config.limits[:max_render_frames]})"
      end

      def coalesce_frames(frames)
        frames.each_with_object([]) do |frame, result|
          if result.last && frame_key(result.last) == frame_key(frame)
            result.last[:delay] += frame[:delay]
          else
            result << frame.merge(lines: frame[:lines].dup)
          end
        end
      end

      def frame_key(frame)
        [frame[:lines].map(&:to_h), frame[:window]]
      end

      def playback_frames(frames)
        frames = frames.reverse if config.animation[:direction] == 'reverse'
        offset = config.animation[:loop_offset]
        if offset >= frames.size
          raise ValidationError, "animation.loop_offset must be less than the #{frames.size} rendered frames"
        end

        frames = frames.rotate(offset)
        return frames unless config.animation[:direction] == 'ping_pong' && frames.size > 2

        frames + frames[1...-1].reverse
      end

      def validate_workload(frames, scale:, shadow:)
        total_pixels = maximum_frame_pixels(frames, scale: scale, shadow: shadow) * frames.size
        if total_pixels > config.limits[:max_total_pixels]
          raise ResourceLimitError,
                "Animation workload is too large (#{total_pixels} pixels, max #{config.limits[:max_total_pixels]})"
        end

        estimated_bytes = total_pixels * 4
        return if estimated_bytes <= config.limits[:max_temp_bytes]

        raise ResourceLimitError,
              "Animation temporary data is too large (#{estimated_bytes} bytes, max #{config.limits[:max_temp_bytes]})"
      end

      def raw_bytes(frames, scale:, shadow:)
        maximum_frame_pixels(frames, scale: scale, shadow: shadow) * frames.size * 4
      end

      def validate_video_frame_count(frames)
        speed = Rational(config.animation[:playback_speed].to_s)
        count = (frames.sum { |frame| frame[:delay] } * config.animation[:framerate] / (1_000 * speed)).ceil
        limit = config.limits[:max_render_frames] * VIDEO_FRAMES_PER_RENDER_FRAME
        return if count <= limit

        raise ResourceLimitError, "Video would have #{count} frames (max #{limit}); shorten it or write a GIF, which repeats no frames"
      end

      def maximum_frame_pixels(frames, scale:, shadow:)
        visible_lines = fixed_visible_lines(frames)
        frames.map do |frame|
          geometry = renderer_for(frame, visible_lines).estimate(scale: scale, shadow: shadow)
          geometry[:canvas_width] * geometry[:canvas_height]
        end.max || 0
      end

      def fixed_visible_lines(frames)
        config.window[:visible_lines] || [frames.map { |frame| frame[:lines].size }.max.to_i, 1].max
      end
    end
  end
end
