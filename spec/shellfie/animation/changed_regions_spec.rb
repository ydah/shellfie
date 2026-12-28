# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/animation/changed_regions'
require 'shellfie/dependency_checker'

RSpec.describe Shellfie::Animation::ChangedRegions, :integration do
  before { skip 'ImageMagick is not installed' unless Shellfie::DependencyChecker.imagemagick_available? }

  def frame(dir, name, *drawing, size: '30x20', background: 'xc:#101010')
    File.join(dir, "#{name}.png").tap do |path|
      MiniMagick.convert do |convert|
        convert.size size
        convert << background
        convert.merge!(['-alpha', 'set', *drawing])
        convert << "png32:#{path}"
      end
    end
  end

  def detect(*paths)
    described_class.detect(paths) { |batches, &compare| batches.map { |batch| compare.call(*batch) } }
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
