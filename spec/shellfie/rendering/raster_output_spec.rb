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

  def render(window: {}, lines: [Shellfie::Line.new(output: 'x')], **options)
    config = Shellfie::Config.new(window: { width: 400, exact_size: true }.merge(window), lines: lines, **options)
    Dir.mktmpdir do |dir|
      MiniMagick::Image.open(Shellfie.render(config, output: File.join(dir, 'out.png'), shadow: false)).get_pixels
    end
  end

  def columns(rows, color)
    rows.flat_map { |row| row.each_index.select { |x| row[x] == color } }.uniq
  end
end
