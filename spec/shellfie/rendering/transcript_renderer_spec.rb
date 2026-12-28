# frozen_string_literal: true

require 'json'
require 'spec_helper'
require 'shellfie/rendering/transcript_renderer'
require 'shellfie/terminal/screen'
require 'tmpdir'

RSpec.describe Shellfie::Rendering::TranscriptRenderer do
  it 'writes the final semantic transcript as text and JSON' do
    config = Shellfie::Config.new(
      lines: [Shellfie::Line.new(output: "\e[31mready\e[0m")],
      animation: { final_delay: 0 },
      frames: [Shellfie::Frame.new(prompt: '$ ', type: 'go', delay: 1)]
    )

    Dir.mktmpdir do |dir|
      text_path = File.join(dir, 'session.txt')
      json_path = File.join(dir, 'session.json')
      described_class.new(config).render(text_path, format: 'txt')
      described_class.new(config).render(json_path, format: 'json')

      expect(File.read(text_path)).to eq("ready\n$ go\n")
      document = JSON.parse(File.read(json_path))
      expect(document).to include('title' => 'Terminal', 'version' => 1)
      expect(document.dig('lines', 0, 'output')).to eq('ready')
    end
  end

  it 'preserves ANSI and writes asciicast v2 events' do
    config = Shellfie::Config.new(lines: [Shellfie::Line.new(output: "\e[31mred\e[0m")])
    Dir.mktmpdir do |dir|
      ansi = File.join(dir, 'out.ansi')
      cast = File.join(dir, 'out.cast')
      described_class.new(config).render(ansi, format: 'ansi')
      described_class.new(config).render(cast, format: 'asciicast')

      expect(File.binread(ansi)).to include("\e[31mred")
      lines = File.readlines(cast)
      expect(JSON.parse(lines.first)).to include('version' => 2)
      expect(JSON.parse(lines.last)).to include(0.0, 'o')
    end
  end

  it 'keeps line breaks of multi-line output in text and JSON' do
    config = Shellfie::Config.new(lines: [Shellfie::Line.new(prompt: '$ ', command: 'ls', output: "one\n\e[31mtwo\e[0m")])

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out')
      described_class.new(config).render(path, format: 'txt')
      expect(File.read(path)).to eq("$ ls\none\ntwo\n")
      described_class.new(config).render(path, format: 'json')
      expect(JSON.parse(File.read(path)).dig('lines', 0, 'output')).to eq("one\ntwo")
    end
  end

  def play(config)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'out.cast')
      described_class.new(config).render(path, format: 'cast')
      header, *events = File.readlines(path).map { |line| JSON.parse(line) }
      screen = Shellfie::Terminal::Screen.new(columns: header['width'], rows: header['height'])
      events.each { |_time, _kind, text| screen.feed(text) }
      [header, events, screen.lines]
    end
  end

  it 'plays multi-line output from the first column on a screen that fits it' do
    config = Shellfie::Config.new(lines: [Shellfie::Line.new(prompt: '$ ', command: 'ls', output: "one\ntwo")])

    header, _events, lines = play(config)

    expect(header).to include('width' => 66, 'height' => 3)
    expect(lines).to eq(['$ ls', 'one', 'two'])
  end

  it 'types commands and follows the timing of the animation in asciicasts' do
    config = Shellfie::Config.new(
      lines: [Shellfie::Line.new(output: 'ready')],
      animation: { typing_speed: 100, command_delay: 300, output_delay: 50, final_delay: 1_000, playback_speed: 2 },
      frames: [Shellfie::Frame.new(prompt: '$ ', type: '日本'), Shellfie::Frame.new(output: "a\nb", delay: 400)]
    )

    header, events, lines = play(config)

    expect(header['height']).to eq(4)
    expect(lines).to eq(['ready', '$ 日本', 'a', 'b'])
    expect(events.map { |_time, _kind, text| text }).to include("\r\n$ ", '日', '本', "\r\na")
    expect(events.last.first).to eq(1.05)
  end

  it 'replaces the screen for screen frames in asciicasts' do
    config = Shellfie::Config.new(
      window: { visible_lines: 5 },
      frames: [Shellfie::Frame.new(screen: %w[one two], delay: 10), Shellfie::Frame.new(screen: ['three'], delay: 10)]
    )

    header, _events, lines = play(config)

    expect(header['height']).to eq(5)
    expect(lines).to eq(['three'])
  end
end
