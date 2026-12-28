# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Shellfie::Terminal::TextMetrics do
  it 'reports its Unicode profile and supports ambiguous-width terminals' do
    expect(described_class::UNICODE_VERSION).to match(/\A\d+\.\d+\.\d+\z|unknown/)
    expect(described_class.cell_width('·', ambiguous_width: 1)).to eq(1)
    expect(described_class.cell_width('·', ambiguous_width: 2)).to eq(2)
  end

  it 'treats emoji presentation graphemes as two cells' do
    expect(described_class.grapheme_width('1️⃣')).to eq(2)
    expect(described_class.grapheme_width('©️')).to eq(2)
  end

  it 'matches terminal widths for emoji, text symbols, and supplementary ideographs' do
    widths = { '✅' => 2, '⚡' => 2, '👍' => 2, '𠮷' => 2, '✓' => 1, '★' => 1, "\u{1f321}" => 1 }

    widths.each { |text, width| expect(described_class.cell_width(text)).to eq(width), text }
  end

  it 'agrees between whole strings and individual graphemes' do
    ["abc", "a\tb", "a\r\nb", "e\u0301x", '日本 ok'].each do |text|
      total = described_class.graphemes(text).sum { |grapheme| described_class.grapheme_width(grapheme) }
      expect(described_class.cell_width(text)).to eq(total)
    end
  end

  it 'draws the boundaries of wide and combining characters' do
    wide = [0x1100..0x115f, 0x231a..0x231b, 0x2329..0x232a, 0x2e80..0x303e, 0x3040..0xa4cf, 0xa960..0xa97c, 0xac00..0xd7a3,
            0xf900..0xfaff, 0xfe10..0xfe19, 0xfe30..0xfe6f, 0xff00..0xff60, 0xffe0..0xffe6, 0x1b000..0x1b2ff,
            0x1f200..0x1f265, 0x20000..0x3fffd]
    combining = [0x0300..0x036f, 0x1ab0..0x1aff, 0x1dc0..0x1dff, 0x20d0..0x20ff, 0xfe00..0xfe0f, 0xfe20..0xfe2f,
                 0xe0100..0xe01ef]

    { 2 => wide, 0 => combining }.each do |width, ranges|
      ranges.each do |range|
        widths = [range.begin - 1, range.begin, range.end, range.end + 1].map { |code| described_class.char_width([code].pack('U')) }
        expect(widths[1, 2]).to eq([width, width]), range.inspect
        expect(widths.values_at(0, 3)).not_to include(width), range.inspect
      end
    end
  end

  it 'gives control characters no width' do
    { "\x1f" => 0, ' ' => 1, '~' => 1, "\x7f" => 0, "\u0080" => 1, "\u0301" => 0, '' => 0 }.each do |text, width|
      expect(described_class.cell_width(text)).to eq(width), text.inspect
      expect(described_class.grapheme_width(text)).to eq(width), text.inspect
      expect(described_class.char_width(text)).to eq(width), text.inspect unless text.empty?
    end
  end

  it 'widens only the characters in ambiguous ranges' do
    { '¡' => 2, '¢' => 1, '♬' => 2, '♮' => 1, 'a' => 1, '日' => 2 }.each do |text, width|
      expect(described_class.cell_width(text, ambiguous_width: 2)).to eq(width), text
    end
  end

  it 'recognizes graphemes drawn as emoji' do
    drawn = ['✅', '❤️', '1️⃣', "1\u20e3", '🇯🇵', '👩‍💻']
    expect(drawn.map { |text| described_class.emoji_presentation?(text) }).to all(be(true))
    expect(['❤', '1', '日', "\u{1f1ef}"].map { |text| described_class.emoji_presentation?(text) }).to all(be(false))
  end

  it 'cuts text at cell boundaries' do
    expect(described_class.take_cells('a日本', 4)).to eq('a日')
    expect(described_class.take_cells('a日本', 5)).to eq('a日本')
    expect(described_class.drop_cells('a日本', 1)).to eq('日本')
    expect(described_class.drop_cells('a日本', 2)).to eq('本')
    expect(described_class.drop_cells('a日本', 0)).to eq('a日本')
    expect(described_class.split_cells('a日本b', 3)).to eq(%w[a日 本b])
    expect(described_class.split_cells('日本', 1)).to eq(%w[日 本])
    expect(described_class.split_cells('日本', 0)).to eq(%w[日本])
    expect(described_class.split_cells('', 3)).to eq([])
    expect(described_class.pixel_width('日a', 14)).to eq(26)
  end
end
