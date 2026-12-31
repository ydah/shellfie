# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'
require 'shellfie/animation/frame_file'

RSpec.describe Shellfie::Animation::FrameFile do
  it 'packs raw pixels and images of different sizes in a square without padding between them' do
    Dir.mktmpdir('shellfie-pack') do |dir|
      paths = { 'a' => [3, 2], 'b' => [1, 5] }.map do |name, (width, height)|
        File.join(dir, name).tap { |path| File.binwrite(path, described_class.rgba_header(width, height) + (name * 4 * width * height)) }
      end
      packed = File.join(dir, 'packed.pam')
      raw = File.join(dir, 'raw').tap { |path| File.binwrite(path, 'cccc') }
      described_class.pack(paths, packed, raw: raw)

      expect(described_class.size(packed)).to eq([4, 3])
      expect(described_class).to be_rgba(packed)
      expect(described_class.pixels(packed, 48)).to eq('cccc' + ('aaaa' * 6) + ('bbbb' * 5))
      expect(File.size(packed)).to eq(described_class.rgba_header(4, 3).bytesize + 48)
    end
  end
end
