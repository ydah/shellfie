# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/rendering/font_file'
require 'tempfile'

RSpec.describe Shellfie::Rendering::FontFile do
  let(:png) { "\x89PNG\r\n\x1a\nimage".b }

  def with_font(tables)
    offset = 12 + (tables.size * 16)
    directory = tables.map do |tag, data|
      [tag, 0, offset, data.bytesize].pack('a4NNN').tap { offset += data.bytesize }
    end
    Tempfile.create(['font', '.ttf'], binmode: true) do |file|
      file.write([0x00010000, tables.size, 0, 0, 0].pack('Nn4'), *directory, *tables.values)
      file.close
      yield described_class.load(file.path)
    end
  end

  # Format 4 maps A-B to glyphs 1-2; format 12 maps U+1F600 to glyph 3.
  def character_map
    segments = [4, 32, 0, 4, 0, 0, 0, 0x42, 0xffff, 0, 0x41, 0xffff, (1 - 0x41) & 0xffff, 1, 0, 0].pack('n*')
    groups = [12, 0, 28, 0, 1, 0x1f600, 0x1f600, 3].pack('nnN*')
    [0, 2, 3, 1, 20, 3, 10, 20 + segments.bytesize].pack('nnnnNnnN') + segments + groups
  end

  def metrics
    {
      'head' => ("\0" * 18) + [1000].pack('n'),
      'hhea' => ("\0" * 34) + [2].pack('n'),
      'hmtx' => [500, 0, 600, 0, 0, 0].pack('n*')
    }
  end

  it 'reports character coverage and advances' do
    with_font(metrics.merge('cmap' => character_map)) do |font|
      expect(font.covers?('A')).to be(true)
      expect(font.covers?("A\u0301")).to be(true)
      expect(font.covers?("\u{1f600}")).to be(true)
      expect(font.covers?('C')).to be(false)
      expect(font.covers?('日')).to be(false)
      expect(font.advance('A')).to eq(0.6)
      expect(font).not_to be_color
      expect(font.bitmap_path('A', 14)).to be_nil
    end
  end

  it 'extracts the closest embedded color bitmap' do
    strike = lambda do |ppem, data|
      record = "\0\0\0\0png ".b + data
      [ppem, 72, 24, 24, 24, 24, 24 + record.bytesize].pack('nnN*') + record
    end
    small = strike.call(20, 'small'.b)
    large = strike.call(40, png)
    sbix = [1, 0, 2, 16, 16 + small.bytesize].pack('nnN*') + small + large

    with_font(metrics.merge('cmap' => character_map, 'sbix' => sbix)) do |font|
      expect(font).to be_color
      expect(File.binread(font.bitmap_path("\u{1f600}", 28))).to eq(png)
      expect(font.bitmap_path('A', 28)).to be_nil
    end
  end

  it 'returns nil for files that are not readable fonts' do
    expect(described_class.load(__FILE__)).to be_nil
    expect(described_class.load('/missing/font.ttf')).to be_nil
  end
end
