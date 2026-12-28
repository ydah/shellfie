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

  describe 'composed emoji' do
    # Glyphs: 1-2 are the regional indicators J and P, 3 is a runner, 4 is ZWJ, 5 is the female sign, 6 is a skin tone,
    # 7 is the flag of Japan, 8 is a running woman with that skin tone, and 9 refers to glyph 7.
    let(:cmap) do
      groups = { 0x200d => 4, 0x2640 => 5, 0x1f1ef => 1, 0x1f1f5 => 2, 0x1f3c3 => 3, 0x1f3fd => 6 }
      [0, 1, 3, 10, 12].pack('nnnnN') +
        [12, 0, 16 + (groups.size * 12), 0, groups.size].pack('nnN*') +
        groups.sort.flat_map { |codepoint, glyph| [codepoint, codepoint, glyph] }.pack('N*')
    end
    let(:sbix) do
      records = Array.new(10) { |glyph| [3, 7, 8].include?(glyph) ? "\0\0\0\0png ".b + png + glyph.to_s : ''.b }
      records[9] = "\0\0\0\0dupe".b + [7].pack('n')
      offsets = records.each_with_object([4 + (11 * 4)]) { |record, result| result << (result.last + record.bytesize) }
      [1, 0, 1, 12, 40, 72, *offsets].pack('nnNNnnN*') + records.join
    end
    let(:flag) { "\u{1f1ef}\u{1f1f5}" }
    let(:runner) { "\u{1f3c3}\u{1f3fd}\u200d\u2640\ufe0f" }

    def drawn_glyph(font, grapheme)
      path = font.bitmap_path(grapheme, 40)
      path && File.binread(path)[-1]
    end

    it 'finds glyphs by name in Apple fonts' do
      names = %w[u1F1EF u1F1F5 u1F3C3.0 ZWJ u2640 tone u1F1EF_u1F1F5 u1F3C3.3.W u1F1F5_u1F1EF]
      post = [0x20000].pack('N') + ("\0" * 28) + [10, 0, *(258..266)].pack('n*') +
             names.map { |name| [name.bytesize].pack('C') + name }.join

      with_font(metrics.merge('cmap' => cmap, 'sbix' => sbix, 'post' => post)) do |font|
        expect(drawn_glyph(font, flag)).to eq('7')
        expect(drawn_glyph(font, runner)).to eq('8')
        expect(drawn_glyph(font, flag.reverse)).to eq('7')
        expect(drawn_glyph(font, "\u{1f3c3}\u200d\u{1f3c3}")).to eq('3')
        expect(drawn_glyph(font, "\u{1f1ef}\u{1f1ef}")).to be_nil
      end
    end

    it 'finds glyphs by ligature in OpenType fonts' do
      ligature = ->(glyph, *rest) { [1, 4, glyph, rest.size + 1, *rest].pack('n*') }
      sets = [ligature.call(7, 2), ligature.call(8, 6, 4, 5)]
      coverage = [1, 2, 1, 3].pack('n*')
      subtable = [1, 10, 2, 18, 18 + sets.first.bytesize].pack('n*') + coverage + sets.join
      gsub = [1, 0, 0, 0, 10].pack('n*') + [1, 4].pack('n*') + [4, 0, 1, 8].pack('n*') + subtable

      with_font(metrics.merge('cmap' => cmap, 'sbix' => sbix, 'GSUB' => gsub)) do |font|
        expect(drawn_glyph(font, flag)).to eq('7')
        expect(drawn_glyph(font, runner)).to eq('8')
        expect(drawn_glyph(font, flag.reverse)).to be_nil
      end
    end
  end

  it 'returns nil for files that are not readable fonts' do
    expect(described_class.load(__FILE__)).to be_nil
    expect(described_class.load('/missing/font.ttf')).to be_nil
  end
end
