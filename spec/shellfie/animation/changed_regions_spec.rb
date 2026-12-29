# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/animation/changed_regions'
require 'shellfie/dependency_checker'

RSpec.describe Shellfie::Animation::ChangedRegions, :integration do
  before { skip 'ImageMagick is not installed' unless Shellfie::DependencyChecker.imagemagick_available? }

  def frame(dir, name, *drawing, size: '30x20', background: 'xc:#101010', type: 'png32')
    File.join(dir, "#{name}.#{type.delete('0-9')}").tap do |path|
      MiniMagick.convert do |convert|
        convert.size size
        convert << background
        convert.merge!(['-alpha', 'set', *drawing])
        convert.depth 8
        convert << "#{type}:#{path}"
      end
    end
  end

  def regions(*paths)
    described_class.detect(paths) { |batches, &compare| batches.map { |batch| compare.call(*batch) } }
  end

  def detect(*paths)
    regions(*paths)&.map { |region| region.first(4) }
  end

  it 'returns the smallest rectangle that covers every changed pixel' do
    Dir.mktmpdir('shellfie-regions') do |dir|
      plain = frame(dir, 'plain')
      dots = frame(dir, 'dots', '-fill', 'white', '-draw', 'point 3,4 point 20,9')
      corner = frame(dir, 'corner', '-fill', 'white', '-draw', 'point 0,0 point 29,19')

      expect(detect(plain)).to eq([[30, 20, 0, 0]])
      expect(detect(plain, dots, dots, plain, corner))
        .to eq([[30, 20, 0, 0], [18, 6, 3, 4], [1, 1, 0, 0], [18, 6, 3, 4], [30, 20, 0, 0]])
    end
  end

  it 'gives the pixels of every region' do
    Dir.mktmpdir('shellfie-regions') do |dir|
      small = frame(dir, 'small', '-fill', '#ff8000', '-draw', 'point 3,4 point 5,9')
      large = frame(dir, 'large', '-fill', '#0080ff', '-draw', 'rectangle 1,1 28,18')
      result = regions(small, large, small, frame(dir, 'dot', '-fill', '#ff8000', '-draw', 'point 3,4'))

      expect(result.map { |region| File.file?(region.last) }).to eq([true, false, false, true])
      result.zip([small, large, small, File.join(dir, 'dot.png')]) do |(width, height, x, y, image), path|
        pixels = [image, "#{path}[#{width}x#{height}+#{x}+#{y}]"].map do |source|
          IO.popen(MiniMagick.convert.merge!([source, '-depth', '8', 'rgba:-']).command, 'rb', &:read)
        end
        expect(pixels.first.bytesize).to eq(width * height * 4)
        expect(pixels.first).to eq(pixels.last)
      end
    end
  end

  it 'reads frames of plain pixels, with and without colors' do
    drawings = { orange: 'point 3,4 point 5,9', '#0080ff': 'rectangle 1,1 28,18', red: 'point 0,0' }
    [drawings, drawings.transform_keys { |color| { orange: :white, red: :gray }.fetch(color, :black) }].each do |frames|
      Dir.mktmpdir('shellfie-regions') do |dir|
        png, pam = %w[png32 pam].map do |type|
          paths = frames.each_with_index.map { |(color, drawing), index| frame(dir, index, '-fill', color.to_s, '-draw', drawing, type: type) }
          regions(*paths).map do |*area, image|
            [area, IO.popen(MiniMagick.convert.merge!([image, '-depth', '8', 'rgba:-']).command, 'rb', &:read)]
          end
        end
        expect(png.size).to eq(3)
        expect(pam).to eq(png)
      end
    end
  end

  it 'compares every frame with the one before it across batches' do
    Dir.mktmpdir('shellfie-regions') do |dir|
      paths = Array.new(20) { |x| frame(dir, x, '-fill', 'white', '-draw', "point #{x},#{x}") }
      expect(detect(*paths)).to eq([[30, 20, 0, 0], *(0..18).map { |x| [2, 2, x, x] }])
    end
  end

  it 'gives up when a frame has to clear pixels or has another size' do
    Dir.mktmpdir('shellfie-regions') do |dir|
      plain = frame(dir, 'plain')
      clear = frame(dir, 'clear', background: 'xc:none')
      text = frame(dir, 'text', '-fill', 'white', '-draw', 'rectangle 2,2 5,5', background: 'xc:none')

      expect(detect(plain, frame(dir, 'large', size: '31x20'))).to be_nil
      expect(detect(text, clear)).to be_nil
      expect(detect(clear, text)).to eq([[30, 20, 0, 0], [4, 4, 2, 2]])
    end
  end
end
