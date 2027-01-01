# frozen_string_literal: true

module Shellfie
  module Animation
    # Joins animated WebP files of the same size, so that parts of a long animation can be made at the same time.
    module WebPFile
      HEADER_BYTES = 12
      DURATION = (12..14).freeze
      FLAGS = 15
      DISPOSE = 1
      private_constant :HEADER_BYTES, :DURATION, :FLAGS, :DISPOSE

      class << self
        # Images are drawn over the one before them. So every file but the first has to start with the last image of the
        # file before it, which is left out here; its time in milliseconds is the one of its other images.
        # Returns false without writing anything when the files cannot be joined.
        def join(files, output)
          (path, _time), *others = files
          header, frames = read(path)
          return false if frames.empty?

          others.each do |other, time|
            repeated, *added = read(other).last
            return false if repeated && repeated.getbyte(FLAGS).anybits?(DISPOSE)

            # Encoders show an image longer instead of writing the same one again.
            frames[-1] = extend(frames.last, time - added.sum { |frame| duration(frame) })
            frames.concat(added)
          end
          write(output, header + frames.map { |frame| ['ANMF', frame] })
          true
        end

        private

        # Returns the chunks before the images, and the data of the images.
        def read(path)
          data = File.binread(path)
          position = HEADER_BYTES
          chunks = []
          while position < data.bytesize
            name, size = data.byteslice(position, 8).unpack('a4V')
            chunks << [name, data.byteslice(position + 8, size)]
            position += 8 + size + (size % 2)
          end
          images, others = chunks.partition { |name, _content| name == 'ANMF' }
          [others.select { |name, _content| %w[VP8X ICCP ANIM].include?(name) }, images.map(&:last)]
        end

        def duration(frame)
          "#{frame.byteslice(DURATION)}\0".unpack1('V')
        end

        def extend(frame, time)
          return frame unless time.positive?

          frame.byteslice(0...DURATION.begin) + [duration(frame) + time].pack('V').byteslice(0, 3) + frame.byteslice(FLAGS..)
        end

        def write(output, chunks)
          body = chunks.map { |name, content| [name, content.bytesize].pack('a4V') + content + ("\0" * (content.bytesize % 2)) }
          File.binwrite(output, "#{['RIFF', body.sum(&:bytesize) + 4, 'WEBP'].pack('a4Va4')}#{body.join}")
        end
      end
    end
  end
end
