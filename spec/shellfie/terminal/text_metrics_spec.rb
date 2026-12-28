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
end
