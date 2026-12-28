# frozen_string_literal: true

require 'spec_helper'
require 'mini_magick'
require 'tmpdir'
require 'shellfie/dependency_checker'

RSpec.describe 'raster output', :integration do
  before { skip 'ImageMagick is not available' unless Shellfie::DependencyChecker.imagemagick_available? }

  it 'paints the window chrome, colored text, and text backgrounds where they belong' do
    pixels = render(
      theme: 'macos',
      colors: { background: '#102030', title_bar: '#405060', title_bar_border: '#405060', blue: '#0000ff' },
      font: { size: 40, line_height: 1.5 },
      lines: [Shellfie::Line.new(output: "\e[38;2;255;0;0mMMMM\e[0m\e[44m    ")]
    )

    expect([pixels[14][16], pixels[14][36], pixels[14][56]]).to eq([[255, 95, 86], [255, 189, 46], [39, 201, 63]])
    expect(pixels[20][380]).to eq([64, 80, 96])
    expect(pixels[100][380]).to eq([16, 32, 48])

    text_row = pixels[48...108]
    red = columns(text_row, [255, 0, 0])
    blue = columns(text_row, [0, 0, 255])
    expect(red).not_to be_empty
    expect(blue.size).to be > 60
    expect(red.max).to be < blue.max
    expect(columns(pixels[0...48] + pixels[108..], [255, 0, 0])).to be_empty
  end

  { 'macos' => :left, 'ubuntu' => :right, 'windows' => :right }.each do |theme, side|
    it "draws the #{theme} window buttons on the #{side}" do
      bar = render(theme: theme, title: '', colors: { title_bar: '#405060', title_bar_border: '#405060', border: '#405060' })[10..18]
      sides = { left: bar.map { |row| row[10...100] }, right: bar.map { |row| row[-100...-10] } }

      expect(sides.delete(side).flatten(1).uniq).not_to eq([[64, 80, 96]])
      expect(sides.values.first.flatten(1).uniq).to eq([[64, 80, 96]])
    end
  end

  it 'puts the window buttons where SVG output has them' do
    %w[macos ubuntu].each do |theme|
      pixels = render(theme: theme, title: '')
      config = Shellfie::Config.new(theme: theme, window: { width: 400, exact_size: true }, lines: [Shellfie::Line.new(output: 'x')])
      Shellfie.render(config, output: '-', format: 'svg', shadow: false).scan(/<circle cx="(\d+)" cy="(\d+)" r="[\d.]+" fill="#(\h{6})"/) do |x, y, color|
        rgb = color.scan(/../).map { |channel| channel.to_i(16) }
        row = pixels[y.to_i].each_index.select { |column| pixels[y.to_i][column] == rgb }
        expect((row.min + row.max) / 2.0).to be_within(1).of(x.to_i), "#{theme} #{color}"
      end
    end
  end

  it 'draws window icons, borders, separators, and selected lines' do
    pixels = render(
      theme: 'windows', title: '', headless: false, font: { size: 20, line_height: 2.0 },
      colors: { background: '#000010', title_bar: '#000020', title_bar_border: '#000030', border: '#000040',
                title_text: '#000050', selection: '#000060' },
      lines: [Shellfie::Line.new(output: ' '), Shellfie::Line.new(output: ' ', selected: true)]
    )
    blue = ->(x, y) { pixels[y][x].last }

    expect([blue.call(285, 16), blue.call(326, 16), blue.call(336, 16), blue.call(326, 11), blue.call(377, 16)])
      .to eq([0x50, 0x50, 0x50, 0x50, 0x50])
    expect([blue.call(285, 11), blue.call(331, 16), blue.call(377, 11), blue.call(200, 16)]).to all(eq(0x20))
    expect([blue.call(200, 31), blue.call(0, 100), blue.call(399, 100), blue.call(200, 151)]).to eq([0x30, 0x40, 0x40, 0x40])
    expect([blue.call(200, 60), blue.call(200, 89), blue.call(200, 95), blue.call(200, 130), blue.call(10, 110)])
      .to eq([0x10, 0x10, 0x60, 0x60, 0x10])
  end

  it 'draws text decorations and hides concealed text' do
    lines = ["\e[31;4m    ", "\e[31;9m    ", "\e[31;53m    ", "\e[31;4;58;2;0;0;255m    ", "\e[31;4:2m    ", "\e[31;4:3;8mMMMM",
             "\e[31;4:4m          ", "\e[31;4:5m          "]
    pixels = render(headless: true, window: { padding: 0 }, font: { size: 24, line_height: 2.0 },
                    colors: { background: '#000000', red: '#ff0000', border: '#000000' }, lines: lines.map { |line| Shellfie::Line.new(output: "\e[0m#{line}") })
    rows = lambda do |index, color|
      pixels[index * 48, 48].each_index.select { |y| pixels[(index * 48) + y][20] == color }
    end

    expect(rows.call(0, [255, 0, 0])).to all(be_between(26, 28)).and(satisfy(&:any?))
    expect(rows.call(1, [255, 0, 0])).to all(be_between(14, 16)).and(satisfy(&:any?))
    expect(rows.call(2, [255, 0, 0]) + rows.call(1, [255, 0, 0])).to include(be_between(0, 1))
    expect(rows.call(3, [0, 0, 255])).to all(be_between(26, 28)).and(satisfy(&:any?))
    expect(pixels[3 * 48, 48].flatten(1).map(&:first).max).to eq(0)
    expect(rows.call(4, [255, 0, 0]).slice_when { |left, right| right > left + 1 }.count).to eq(2)
    expect(pixels[5 * 48, 48].flatten.uniq).to eq([0])
    gaps = [6, 7].map { |index| pixels[(index * 48) + 27].first(140).slice_when { |left, right| (left.first > 127) != (right.first > 127) }.count }
    expect(gaps).to all(be > 10)
    expect(gaps.first).to be > gaps.last
    expect(pixels[27][70]).to eq([0, 0, 0])
  end

  it 'dims text and swaps the colors of reversed text' do
    options = { headless: true, window: { padding: 0 }, font: { size: 40 }, colors: { background: '#000000', foreground: '#00ff00', border: '#000000' } }
    greens = ->(output) { render(lines: [Shellfie::Line.new(output: output)], **options).flatten(1).map { |pixel| pixel[1] } }

    expect(greens.call('MMMM').max).to eq(255)
    expect(greens.call("\e[2mMMMM").max).to be_within(3).of(153)
    expect(greens.call("\e[7m    ").count(255)).to be_within(200).of(96 * 56)
  end

  it 'blurs the shadow around the window at any size' do
    [6, 40].each do |blur|
      pixels = render(shadow: true, title: '', window: { exact_size: false, background_gradient: %w[#ffffff #ffffff] },
                      window_decoration: { shadow: { blur: blur, offset_x: 0, offset_y: 0, color: '#000000' } })
      margin = blur + 10
      expect(pixels.first.size).to eq(400 + (margin * 2))
      column = pixels.map { |row| row[pixels.first.size / 2].sum }
      expect(column[margin - 2]).to be_between(100, 700)
      expect(column[0]).to be > column[margin - 2]
    end
  end

  it 'paints gradients and transparent canvases, and trims them' do
    box = { exact_size: false, margin: 20 }
    pixels = render(window: { **box, background_gradient: %w[#ff0000 #0000ff] })
    expect([pixels.first[200], pixels.last[200]]).to eq([[255, 0, 0], [0, 0, 255]])

    { false => [440, 128], true => [401, 89] }.each do |trim, (width, height)|
      Dir.mktmpdir do |dir|
        config = Shellfie::Config.new(window: { width: 400, trim: trim, **box }, lines: [Shellfie::Line.new(output: 'x')])
        image = MiniMagick::Image.open(Shellfie.render(config, output: File.join(dir, 'out.png'), shadow: false, transparent: true))
        expect([image.width, image.height]).to match([be_within(2).of(width), be_within(2).of(height)])
        expect(image['%[fx:p{0,0}.a]'].to_f).to eq(0) unless trim
      end
    end
  end

  it 'keeps scrolled lines inside the content area' do
    lines = %w[41 42 44].map { |color| Shellfie::Line.new(output: "\e[#{color}m    ") }
    pixels = render(headless: true, font: { size: 20, line_height: 2.0 }, lines: lines, window: { visible_lines: 2, scroll_offset: 0.5 },
                    colors: { background: '#000000', red: '#ff0000', green: '#00ff00', blue: '#0000ff', border: '#000000' })

    column = pixels.map { |row| row[30] }
    expect(column[0...20].uniq).to eq([[0, 0, 0]])
    expect([column[22], column[38], column[42], column[78], column[82], column[98]])
      .to eq([[255, 0, 0], [255, 0, 0], [0, 255, 0], [0, 255, 0], [0, 0, 255], [0, 0, 255]])
    expect(column[100..].uniq).to eq([[0, 0, 0]])
  end

  it 'embeds the raster image in SVG on request' do
    config = Shellfie::Config.new(window: { width: 200, exact_size: true }, lines: [Shellfie::Line.new(output: 'x')])
    svg = Shellfie.render(config, output: '-', format: 'svg-raster', shadow: false)
    width, height = svg.match(/<svg [^>]*width="(\d+)" height="(\d+)" viewBox="0 0 \1 \2">/).captures.map(&:to_i)
    png = svg[/base64,([^"]+)"/, 1].unpack1('m0')

    expect([width, height]).to eq(png[16, 8].unpack('NN'))
    expect(png).to start_with("\x89PNG".b)
  end

  it 'encodes GIFs with every kind of palette' do
    { 'global' => 256, 'adaptive' => 32, 'theme' => 64 }.each do |palette, colors|
      config = Shellfie::Config.new(
        window: { width: 200 }, animation: { palette: palette, gif_colors: colors, dither: false },
        colors: { background: '#102030' }, frames: [Shellfie::Frame.new(output: "\e[31mred", delay: 100)]
      )

      Dir.mktmpdir do |dir|
        image = MiniMagick::Image.open(Shellfie.render(config, output: File.join(dir, 'out.gif'), shadow: false))
        pixels = image.get_pixels.flatten(1)
        expect(pixels.uniq.size).to be_between(4, colors), palette
        expect(pixels.tally.max_by(&:last).first).to eq([16, 32, 48]), palette
      end
    end
  end

  it 'encodes GIF frame durations at the requested playback speed and loops forever' do
    config = Shellfie::Config.new(
      window: { width: 200 }, animation: { final_delay: 0, playback_speed: 2, loop: true },
      frames: [Shellfie::Frame.new(output: 'a', delay: 200), Shellfie::Frame.new(output: 'b', delay: 500)]
    )

    Dir.mktmpdir do |dir|
      gif = File.binread(Shellfie.render(config, output: File.join(dir, 'out.gif'), shadow: false))

      expect(gif.scan(/\x21\xF9\x04.(..).\x00/mn).flatten.map { |delay| delay.unpack1('v') }).to eq([10, 25])
      expect(gif[/NETSCAPE2\.0\x03\x01(..)/mn, 1].unpack1('v')).to eq(0)
    end
  end

  def render(window: {}, shadow: false, lines: [Shellfie::Line.new(output: 'x')], **options)
    config = Shellfie::Config.new(window: { width: 400, exact_size: true }.merge(window), lines: lines, **options)
    Dir.mktmpdir do |dir|
      MiniMagick::Image.open(Shellfie.render(config, output: File.join(dir, 'out.png'), shadow: shadow)).get_pixels
    end
  end

  def columns(rows, color)
    rows.flat_map { |row| row.each_index.select { |x| row[x] == color } }.uniq
  end
end
