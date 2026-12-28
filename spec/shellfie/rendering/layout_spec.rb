# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'line layout and geometry' do
  # Ten cells per line: 60px of content at a font size of 10.
  def layout(*outputs, window: {}, scale: 1, shadow: false, **options)
    config = Shellfie::Config.new(
      font: { size: 10, line_height: 2.0 }, window: { width: 120, padding: 30 }.merge(window),
      lines: outputs.map { |output| Shellfie::Line.new(output: output) }, **options
    )
    Shellfie::Renderer.new(config).layout(scale: scale, shadow: shadow)
  end

  def texts(geometry)
    geometry[:lines].map { |line| line[:segments].map(&:text) }
  end

  it 'clips lines at the last whole cell' do
    { 'abcdefghij' => ['abcdefghij'], 'abcdefghijk' => ['abcdefghij'], "abcdefgh\e[1mijk" => %w[abcdefgh ij],
      "abcdefghij\e[1mk" => ['abcdefghij'], 'abcdefghi日' => ['abcdefghi'], 'abcdefgh日x' => ['abcdefgh日'], '' => [] }
      .each { |output, expected| expect(texts(layout(output))).to eq([expected]), output.inspect }
  end

  it 'keeps blank lines' do
    expect(texts(layout('a', '', "b\n\nc"))).to eq([['a'], [], ['b'], [], ['c']])
  end

  it 'wraps lines and keeps their styles' do
    wrap = { window: { overflow: 'wrap' } }
    expect(texts(layout('abcdefghijklm', **wrap))).to eq([['abcdefghij'], ['klm']])
    expect(texts(layout('abcdefghij', **wrap))).to eq([['abcdefghij']])
    expect(texts(layout('abcdefghi日', window: { wrap: true }))).to eq([['abcdefghi'], ['日']])

    styles = [1, 3, 4, '4:3', '4;58;5;1', 2, 7, 8, 9, 53, 5, 31, 41]
    styles.each do |style|
      geometry = layout("abcdefgh\e[#{style}mijkl", **wrap)
      expect(texts(geometry)).to eq([%w[abcdefgh ij], ['kl']]), style.to_s
      first, second = geometry[:lines].map { |line| line[:segments].last }
      expect(second).to be_same_style(first), style.to_s
    end
  end

  it 'keeps selection on every wrapped line' do
    config = Shellfie::Config.new(window: { width: 120, padding: 30, wrap: true }, font: { size: 10 },
                                  lines: [Shellfie::Line.new(output: 'abcdefghijklm', selected: true)])

    expect(Shellfie::Renderer.new(config).layout[:lines].map { |line| line[:selected] }).to eq([true, true])
  end

  it 'scrolls long lines to their end' do
    { 'abcdefghij' => ['abcdefghij'], 'abcdefghijkl' => ['cdefghijkl'], "ab\e[1mcdefghijkl" => ['cdefghijkl'],
      "abc\e[1mdefghijkl" => %w[c defghijkl], "a\e[1mb\e[0mcdefghijkl" => ['cdefghijkl'],
      "abcd\e[1mefgh\e[0mijkl" => %w[cd efgh ijkl] }.each do |output, expected|
      expect(texts(layout(output, window: { overflow: 'scroll' }))).to eq([expected]), output.inspect
    end
  end

  it 'shows the last lines that fit' do
    lines = %w[a b c d e]
    # The title bar takes 28px, the padding 60px, and every line 20px.
    { { visible_lines: 2 } => 2, { max_lines: 3 } => 3, { max_lines: 3, visible_lines: 4 } => 3, { max_lines: 9 } => 5,
      { height: 148 } => 3, { height: 147 } => 2, { max_height: 108 } => 1, { height: 90 } => 1,
      { height: 148, max_lines: 2 } => 2, {} => 5 }.each do |window, count|
      expect(texts(layout(*lines, window: window)).flatten).to eq(lines.last(count)), window.inspect
    end
    expect(texts(layout(*lines, window: { visible_lines: 2, scroll_offset: 0.5 })).flatten).to eq(%w[c d e])
    expect(layout(*lines, window: { max_lines: 9 })).to include(visible_line_count: 9, logical_height: 28 + 60 + (9 * 20))
  end

  it 'sizes the canvas from the window, its margin, and the scale' do
    expect(layout('a')).to include(margin: 10, canvas_width: 140, canvas_height: 128, scaled_height: 108, shadow: false,
                                   scaled_radius: 10, scaled_title_bar: 28, scaled_line_height: 20, scaled_font_size: 10)
    expect(layout('a', scale: 2)).to include(margin: 20, canvas_width: 280, canvas_height: 256, scaled_radius: 20,
                                             scaled_padding: 60, scaled_title_bar: 56, scaled_line_height: 40)
    expect(layout).to include(scaled_height: 108)
    expect(layout('a', window: { height: 300 })).to include(scaled_height: 300)
    expect(layout('a', headless: true)).to include(margin: 0, scaled_height: 80, scaled_radius: 0, scaled_title_bar: 0)
    expect(layout('a', window: { margin: 7 }, scale: 2, shadow: true)).to include(margin: 14, shadow: true)
    expect(layout('a', window: { exact_size: true }, shadow: true)).to include(margin: 0, shadow: false)
  end

  it 'leaves room for the widest side of the shadow' do
    { { blur: 5, offset_x: 0, offset_y: 0 } => 15, { blur: 5, offset_x: -20, offset_y: 0 } => 30,
      { blur: 5, offset_x: 0, offset_y: -30 } => 40 }.each do |shadow, margin|
      expect(layout('a', shadow: true, window_decoration: { shadow: shadow })[:margin]).to eq(margin)
      expect(layout('a', shadow: true, headless: true, scale: 2, window_decoration: { shadow: shadow })[:margin])
        .to eq(margin * 2)
    end
  end

  it 'rejects images with too many pixels' do
    expect(layout('a', limits: { max_pixels: 140 * 128 })[:canvas_width]).to eq(140)
    expect { layout('a', limits: { max_pixels: (140 * 128) - 1 }) }
      .to raise_error(Shellfie::ResourceLimitError, /17920 pixels, max 17919/)
  end
end
