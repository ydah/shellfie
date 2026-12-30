# frozen_string_literal: true

require 'spec_helper'

RSpec.describe 'SVG output' do
  let(:palette) do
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

  it 'draws box and block characters as shapes that meet and keeps their text for selection' do
    shapes = lambda do |svg|
      svg.scan(/<path d="(m[^"]*z)"[^>]*crispEdges"\/>/).map do |(path)|
        left = top = 0
        path.scan(/m(-?\d+) (-?\d+)h(\d+)v(\d+)h-\d+z/).map do |match|
          x, y, width, height = match.map(&:to_i)
          [left += x, top += y, width, height]
        end
      end
    end

    svg = render(output: "a██\e[31m█\n███b")
    first, red, below = shapes.call(svg)
    expect([first, red, below].map(&:size)).to eq([1, 1, 1])
    expect(first[0][0] + first[0][2]).to eq(red[0][0])
    expect(below.map { |rectangle| rectangle[1] }.uniq).to eq([first[0][1] + first[0][3]])
    expect(svg[/<path[^>]*fill="#000003"[^>]*>/]).to include('fill-opacity="1"')
    expect(svg).to match(/<tspan x="[\d.]+">a<\/tspan><tspan x="[^>]* fill-opacity="0">██<\/tspan>/)

    x, y, width, height = first[0]
    size = [width / 4, height / 2]
    expect(shapes.call(render(output: 'a▘▗'))).to eq([[[x, y, *size], [x + (width * 3 / 4), y + (height / 2), *size]]])

    svg = render(output: "\e[2;5m─░╭")
    expect(svg.scan(/<path [^>]*class="blink"[^>]*>/).map { |path| path[/(?:fill|stroke)-opacity="([^"]*)"/, 1] }).to eq(%w[0.6 0.15 0.6])
    svg = render(output: "\e[44mab\e[0;34m\ue0b0\ue0b3")
    left, width = svg.match(/<rect x="(\d+)"[^>]*width="(\d+)"[^>]*fill="#000004"/).captures.map(&:to_i)
    expect(svg[/<path d="M ([\d.]+),[^"]* Z"[^>]*fill="#000004"/, 1].to_f).to eq(left + width - 0.5)
    expect(svg.scan(/<path [^>]*fill="none" stroke="#000004"/).size).to eq(1)
    expect(render(output: "\e[8m─")).not_to include('crispEdges')
    expect(render(output: '╱plain')).not_to include('crispEdges')
  end

  it 'stays valid XML when the text or the title has characters that XML forbids' do
    svg = render(output: "a\ufffeb\uffff<", title: "x\u0001\e&")
    expect(svg).to include("a\ufffdb\ufffd&lt;", ">x\ufffd\ufffd&amp;</title>")
  end

  it 'applies each text style only to the text that has it' do
    styles = {
      "\e[1m" => { 'font-weight' => 700 }, "\e[3m" => { 'font-style' => 'italic' },
      "\e[2m" => { 'fill-opacity' => 0.6 }, "\e[4m" => { 'text-decoration' => 'underline' },
      "\e[9m" => { 'text-decoration' => 'line-through' }, "\e[53m" => { 'text-decoration' => 'overline' },
      "\e[4;9m" => { 'text-decoration' => 'underline line-through' }, "\e[4:2m" => { 'text-decoration' => 'underline double' },
      "\e[4:3m" => { 'text-decoration' => 'underline wavy' }, "\e[4:4m" => { 'text-decoration' => 'underline dotted' },
      "\e[4:5m" => { 'text-decoration' => 'underline dashed' }, "\e[58;5;1m" => {}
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

  it 'draws the window, title bar, and content area at every scale' do
    [1, 2].each do |scale|
      svg = render(output: 'x', scale: scale, window: { margin: 5, opacity: 0.5 }, colors: { border: '#000008', title_bar_border: '#000009' })
      left, right, top = [5, 405, 33].map { |value| value * scale }
      window = attributes(svg[%r{<rect (x="#{left}" y="#{left}"[^>]*)/>}, 1])

      expect(window).to eq('x' => left, 'y' => left, 'width' => 400 * scale, 'height' => 108 * scale, 'rx' => 10 * scale,
                           'fill' => '#000001', 'fill-opacity' => 0.5, 'stroke' => '#000008')
      radius = 10 * scale
      expect(svg).to include(
        "<path d=\"M #{left + radius} #{left} H #{right - radius} Q #{right} #{left} #{right} #{left + radius} V #{top} " \
        "H #{left} V #{left + radius} Q #{left} #{left} #{left + radius} #{left} Z\" fill=\"#000006\"/>"
      )
      expect(svg).to include(%(<line x1="#{left}" y1="#{top}" x2="#{right}" y2="#{top}" stroke="#000009"/>))
      expect(attributes(svg[%r{<clipPath id="content-clip"><rect ([^>]*)/>}, 1]))
        .to eq('x' => 35 * scale, 'y' => 63 * scale, 'width' => 340 * scale, 'height' => 20 * scale)
    end
  end

  it 'draws window buttons of every theme inside the title bar' do
    ubuntu = render(output: 'x', theme: 'ubuntu', window: { margin: 5 }, scale: 2)
    expect(ubuntu.scan(/<circle ([^>]*)>/).map { |(circle)| attributes(circle).values_at('cx', 'cy', 'r', 'fill') })
      .to eq([[684, 46, 14, '#f46067'], [724, 46, 14, '#f5bf55'], [764, 46, 14, '#5fc454']])

    windows = render(output: 'x', theme: 'windows', window: { margin: 5 })
    expect(windows).to include(
      '<line x1="285" y1="21" x2="295" y2="21" stroke="#000007"/>',
      '<rect x="331.0" y="16" width="10" height="10" fill="none" stroke="#000007"/>',
      '<path d="M 377.0 16 L 387.0 26 M 387.0 16 L 377.0 26" stroke="#000007"/>'
    )
    expect(text(windows, 'Title &amp; more')).to include('x' => 17, 'text-anchor' => 'start')
  end

  it 'shortens titles that would run into the buttons' do
    title = 'word ' * 30
    { 'macos' => [50, 'middle'], 'ubuntu' => [53, 'middle'], 'windows' => [39, 'start'] }.each do |theme, (cells, anchor)|
      shown = render(output: 'x', theme: theme, title: title)[%r{text-anchor="#{anchor}"[^>]*>([^<]*)</text>}, 1]
      expect(shown).to eq("#{title[0, cells - 3]}..."), "#{theme}: #{shown.inspect}"
    end
    expect(render(output: 'x', title: title, window: { width: 120, padding: 0 })).to match(/text-anchor="middle"[^>]*>w\.\.\.</)
    expect(render(output: 'x', title: title, theme: 'windows', window: { width: 150, padding: 0 })).to match(/text-anchor="start"[^>]*></)
  end

  it 'scales the shadow with the image' do
    shadow = { blur: 6, offset_x: 2, offset_y: 3, color: '#00000a' }
    svg = render(output: 'x', shadow: true, scale: 2, window: { exact_size: false }, window_decoration: { shadow: shadow })

    expect(attributes(svg[/<feDropShadow ([^>]*)>/, 1]))
      .to eq('dx' => 4, 'dy' => 6, 'stdDeviation' => 6, 'flood-color' => '#00000a')
  end

  it 'pins runs of text to the cell grid' do
    svg = render(output: "ab\e[1mcd日e")

    expect(svg).to match(/<text x="30.0" textLength="12.0" lengthAdjust="spacingAndGlyphs" y="68" xml:space="preserve"[^>]*>ab</)
    expect(svg).to include('<tspan x="42.0" textLength="12.0" lengthAdjust="spacingAndGlyphs">cd</tspan><tspan x="54.0">日</tspan><tspan x="66.0">e</tspan>')
    expect(render(output: "a\e[44m日本", window: { ambiguous_width: 2 })).to match(/<rect x="36" y="58" width="24" height="20" fill="#000004"/)
  end

  it 'plays frames by stepping one strip past the content area' do
    renderer, frames = animation([['one', 300], ["one\ntwo", 100], ['two', 600]])
    svg = renderer.animated_svg(frames)

    expect(svg.scan(%r{<g id="(l\d)"><text [^>]*>(\w+)</text></g>})).to eq([%w[l0 one], %w[l1 two]])
    pitch = 40 + 40
    expect(svg.scan(/<use href="#(l\d)" y="(\d+)"/)).to eq(
      [['l0', '58'], ['l0', (58 + pitch).to_s], ['l1', (78 + pitch).to_s], ['l1', (58 + (pitch * 2)).to_s]]
    )
    expect(svg).to include(
      '@keyframes shellfie-frames { 0.0% { transform: translateY(0px); } 30.0% { transform: translateY(-80px); } ' \
      '40.0% { transform: translateY(-160px); } 100% { transform: translateY(-160px); } }',
      '.frames { transform: translateY(-160px); animation: shellfie-frames 1.0s step-end infinite both; }',
      '@media (prefers-reduced-motion: reduce) { .frames { animation: none; } }'
    )
    expect(renderer.animated_svg(frames, loop_count: 2)).to include('step-end 2 both')
    expect(renderer.animated_svg(frames, transparent: true)).not_to include('width="100%"')
    expect(svg).to include('width="100%"')

    still, frames = animation([['x', 0]])
    expect(still.animated_svg(frames)).to include('0.0% { transform: translateY(0px); }', 'shellfie-frames 0.001s')
  end

  def animation(outputs)
    config = Shellfie::Config.new(font: { size: 10, line_height: 2.0 }, window: { width: 400, padding: 30, exact_size: true, visible_lines: 2 })
    frames = outputs.map do |output, delay|
      lines = output.lines(chomp: true).map { |line| Shellfie::Line.new(output: line) }
      frame = Shellfie::Config.new(font: config.font, window: config.window, lines: lines)
      { geometry: Shellfie::Renderer.new(frame).layout, delay: delay }
    end
    [Shellfie::Rendering::SVGRenderer.new(config: config, theme: Shellfie::Themes::Registry.resolve(config)), frames]
  end

  def render(scale: 1, shadow: false, transparent: false, window: {}, colors: {}, **options)
    line = options.slice(:prompt, :command, :output, :selected)
    config = Shellfie::Config.new(
      { title: 'Title & more', colors: palette.merge(colors), font: { size: 10, line_height: 2.0 },
      window: { width: 400, padding: 30, exact_size: true }.merge(window), lines: [Shellfie::Line.new(**line)] }.merge(options.except(*line.keys))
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
