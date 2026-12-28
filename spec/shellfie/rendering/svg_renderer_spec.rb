# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'SVG output' do
  let(:colors) do
    { background: '#000001', foreground: '#000002', red: '#000003', blue: '#000004', selection: '#000005',
      title_bar: '#000006', title_text: '#000007' }
  end

  it 'colors text from the configured palette and swaps the colors of reversed text' do
    svg = render(output: "plain\e[31mred\e[44mboth\e[7mswapped\e[0;7mdefault")

    expect(text(svg, 'plain')).to include('fill' => '#000002')
    expect(text(svg, 'red')).to include('fill' => '#000003')
    expect(text(svg, 'both')).to include('fill' => '#000003')
    expect(backdrop(svg, 'both')).to include('fill' => '#000004')
    expect(text(svg, 'swapped')).to include('fill' => '#000004')
    expect(backdrop(svg, 'swapped')).to include('fill' => '#000003')
    expect(text(svg, 'default')).to include('fill' => '#000001')
    expect(backdrop(svg, 'default')).to include('fill' => '#000002')
  end

  it 'applies each text style only to the text that has it' do
    styles = {
      "\e[1m" => { 'font-weight' => 700 }, "\e[3m" => { 'font-style' => 'italic' },
      "\e[2m" => { 'fill-opacity' => 0.6 }, "\e[4m" => { 'text-decoration' => 'underline' },
      "\e[9m" => { 'text-decoration' => 'line-through' }, "\e[53m" => { 'text-decoration' => 'overline' },
      "\e[4;9m" => { 'text-decoration' => 'underline line-through' }
    }

    styles.each do |sequence, attributes|
      svg = render(output: "#{sequence}styled\e[0mnormal")
      expect(text(svg, 'styled').reject { |name, value| text(svg, 'normal')[name] == value }.except('x'))
        .to eq(attributes)
    end
  end

  it 'places text by padding, title bar, line height, and cell width at every scale' do
    [1, 2].each do |scale|
      svg = render(prompt: 'ab', command: "\e[31mcd", output: 'ef', scale: scale)

      expect(text(svg, 'ab')).to include('x' => 30 * scale, 'y' => (28 + 30 + 10) * scale)
      expect(text(svg, 'cd')['x'] - text(svg, 'ab')['x']).to be_between(10 * scale, 14 * scale)
      expect(text(svg, 'ef')).to include('x' => 30 * scale, 'y' => (28 + 30 + 20 + 10) * scale)
      expect(svg).to include(%(width="#{400 * scale}" height="#{(28 + 60 + 40) * scale}"))
    end
  end

  it 'highlights selected lines behind their text' do
    svg = render(output: 'chosen', selected: true)

    expect(backdrop(svg, 'chosen')).to include('fill' => '#000005', 'x' => 30, 'width' => 340, 'height' => 20)
    expect(render(output: 'chosen')).not_to include('#000005')
  end

  it 'draws the title and window buttons only when the header is enabled' do
    svg = render(output: 'body')

    expect(text(svg, 'Title &amp; more')).to include('x' => 200, 'text-anchor' => 'middle', 'fill' => '#000007')
    expect(svg.scan(/<circle ([^>]*)>/).map { |(circle)| attributes(circle).values_at('cx', 'cy', 'r', 'fill') })
      .to eq([[16, 14, 6, '#ff5f56'], [36, 14, 6, '#ffbd2e'], [56, 14, 6, '#27c93f']])

    headless = render(output: 'body', headless: true)
    expect(headless).not_to match(/<circle|#000006/)
    expect(headless.scan('Title &amp; more').size).to eq(1)
    expect(text(headless, 'body')).to include('y' => 40)
  end

  it 'paints the canvas from the background, a gradient, or nothing' do
    canvas = /<rect width="100%" height="100%" fill="([^"]+)"/
    gradient = render(output: 'x', window: { background_gradient: ['#0000a1', '#0000a2'] })

    expect(render(output: 'x')[canvas, 1]).to eq('#000001')
    expect(gradient[canvas, 1]).to eq('url(#background)')
    expect(gradient.scan(/stop-color="([^"]+)"/).flatten).to eq(['#0000a1', '#0000a2'])
    expect(render(output: 'x', transparent: true)).not_to match(canvas)
  end

  it 'adds a shadow filter only when a shadow is requested' do
    expect(render(output: 'x', shadow: true, window: { exact_size: false })).to include('<filter id="shadow"',
                                                                                        'filter="url(#shadow)"')
    expect(render(output: 'x', window: { exact_size: false })).not_to include('shadow"')
  end

  def render(scale: 1, shadow: false, transparent: false, headless: false, window: {}, **line)
    config = Shellfie::Config.new(
      title: 'Title & more', colors: colors, headless: headless, font: { size: 10, line_height: 2.0 },
      window: { width: 400, padding: 30, exact_size: true }.merge(window), lines: [Shellfie::Line.new(**line)]
    )
    Shellfie::Renderer.new(config).render('-', format: 'svg', scale: scale, shadow: shadow, transparent: transparent)
                      .force_encoding(Encoding::UTF_8)
  end

  def text(svg, content)
    attributes(svg[%r{<text ([^>]*)>#{Regexp.escape(content)}</text>}, 1])
  end

  def backdrop(svg, content)
    attributes(svg[%r{<rect ([^>]*)/>\s*<text [^>]*>#{Regexp.escape(content)}</text>}, 1])
  end

  def attributes(markup)
    markup.to_s.scan(/([\w:-]+)="([^"]*)"/).to_h { |name, value| [name, Float(value, exception: false) || value] }
  end
end
