# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/animation/frame_builder'
require 'shellfie/session/cassette'
require 'tmpdir'

RSpec.describe Shellfie::Session::Cassette do
  it 'round-trips captured events without executing them' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 4, title: 'Replay')
    session.record('hello', delay: 0.1, visible: true, status: 0)

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'session.json')
      described_class.write(path, session)
      replay = described_class.read(path)

      expect(replay.screen.to_s).to eq('hello')
      expect(replay.exit_status).to eq(0)
    end
  end

  it 'exports an editable compose configuration' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 4, title: 'Recording')
    session.record('hello', delay: 0.25, visible: true)

    expect(session.editable_config).to include(
      'version' => 1,
      'title' => 'Recording',
      'frames' => [{ 'screen' => ['hello'], 'delay' => 250 }]
    )
  end

  it 'fits every terminal column by default and respects a configured width' do
    session = Shellfie::Session::Recording.new(columns: 80, rows: 2)
    session.record("#{'x' * 79}|", visible: true)

    [{}, { font: { size: 17 } }, { window: { padding: 3 } }].each do |options|
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'out.svg')
        Shellfie::Renderer.new(session.render_config(theme: 'macos', options: options)).render(path)
        expect(File.read(path)).to include("#{'x' * 79}|</text>"), options.inspect
      end
    end
    expect(session.render_config(theme: 'macos', options: { window: { width: 300 } }).window[:width]).to eq(300)
  end

  it 'never stores hidden terminal content' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 4)
    session.record('TOP_SECRET', visible: false, status: 0)

    expect(JSON.generate(session.to_h)).not_to include('TOP_SECRET')
    expect(session.events.first).to include(text: '', visible: false, status: 0)
  end

  it 'rejects malformed event structures' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'bad.json')
      File.write(path, JSON.generate(version: 1, title: 'bad', columns: 80, rows: 24, events: ['bad']))

      expect { described_class.read(path) }.to raise_error(Shellfie::ParseError, /event/)
    end
  end

  it 'accepts the limits of the format and rejects anything outside it' do
    event = { text: 'x', delay: 0, visible: true, status: 255 }
    valid = { version: 1, title: 'ok', columns: 500, rows: 200, events: [event], captures: { a: ['x'] },
              exit_status: 255 }
    invalid = {
      'version' => { version: 2 }, 'unknown key' => { extra: 1 }, 'title' => { title: 1 },
      'zero columns' => { columns: 0 }, 'zero rows' => { rows: 0 }, 'text columns' => { columns: '80' },
      'too many events' => { events: [event] * 10_001 }, 'no visibility' => { events: [event.merge(visible: nil)] },
      'captures list' => { captures: [] }, 'capture text' => { captures: { a: 'x' } }, 'columns' => { columns: 501 }, 'rows' => { rows: 201 },
      'events' => { events: {} }, 'event key' => { events: [event.merge(extra: 1)] },
      'event text' => { events: [event.merge(text: 1)] }, 'negative delay' => { events: [event.merge(delay: -1)] },
      'visibility' => { events: [event.merge(visible: 'yes')] }, 'screen' => { events: [event.merge(screen: [1])] },
      'event status' => { events: [event.merge(status: 256)] }, 'captures' => { captures: { a: [1] } },
      'exit status' => { exit_status: 256 }
    }

    Dir.mktmpdir do |dir|
      path = File.join(dir, 'session.json')
      File.write(path, JSON.generate(valid))
      expect(described_class.read(path)).to have_attributes(exit_status: 255, captures: { a: ['x'] })

      invalid.each do |name, change|
        File.write(path, JSON.generate(valid.merge(change)))
        expect { described_class.read(path) }.to raise_error(Shellfie::ParseError), name
      end

      ['', '[]', '{'].each do |content|
        File.write(path, content)
        expect { described_class.read(path) }.to raise_error(Shellfie::ParseError), content
      end
      expect { described_class.read(File.join(dir, 'absent.json')) }.to raise_error(Shellfie::ParseError)
    end
  end

  it 'accepts the smallest cassettes and limits their size' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'session.json')
      minimal = JSON.generate(version: 1, title: '', columns: 1, rows: 1)
      File.write(path, minimal)
      expect(described_class.read(path)).to have_attributes(events: [], captures: {}, exit_status: nil)
      event = { text: 'x', delay: 5, status: 0 }
      File.write(path, JSON.generate(version: 1, title: '', columns: 9, rows: 1, events: [event, event.merge(visible: false)]))
      expect(described_class.read(path).screen.to_s).to eq('x')
      expect(described_class.read(path, idle_limit: 2).events.map { |entry| entry[:delay] }).to eq([2, 2])

      File.write(path, minimal)
      stub_const("#{described_class}::MAX_BYTES", minimal.bytesize)
      expect(described_class.read(path).screen.columns).to eq(1)
      stub_const("#{described_class}::MAX_BYTES", minimal.bytesize - 1)
      expect { described_class.read(path) }.to raise_error(Shellfie::ParseError, /too large/)
      expect { described_class.write(path, Shellfie::Session::Recording.new(columns: 1, rows: 1)) }
        .to raise_error(Shellfie::ResourceLimitError, /too large/)
      expect(File.read(path)).to eq(minimal)
    end
  end

  it 'exports visible events with their timing' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 2, title: 'Cast')
    session.record("a\r\n", delay: 1)
    session.record('secret', delay: 1, visible: false)
    session.record('', delay: 0)
    session.record('b', delay: 0.0001, status: 3)
    session.record('', delay: 2)

    expect(session.exit_status).to eq(3)
    expect(session.editable_config['frames']).to eq(
      [{ 'screen' => ['a'], 'delay' => 1_000 }, { 'screen' => %w[a b], 'delay' => 1 }, { 'screen' => %w[a b], 'delay' => 2_000 }]
    )
    expect(session.render_config(theme: 'macos', animated: true).frames.map(&:delay)).to eq([1_000, 1, 2_000])
    expect(session.render_config(theme: 'macos').headless).to be(false)
    expect(session.asciicast).to include('"Cast"').and include('a\r\n')
    expect(session.asciicast).not_to include('secret')
    times = ->(cast) { cast.lines.drop(1).map { |line| JSON.parse(line).first } }
    expect(times.call(session.asciicast(playback_speed: 2)).last).to be_within(0.01).of(times.call(session.asciicast).last / 2)
  end

  it 'renders blank rows of the screen' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 4)
    session.record("a\r\n\r\nb")

    [false, true].each do |animated|
      config = session.render_config(theme: 'macos', animated: animated)
      config = Shellfie::Config.new(lines: Shellfie::Animation::FrameBuilder.new(config).build.last[:lines]) if animated
      expect(Shellfie::Renderer.new(config).layout[:lines].map { |line| line[:segments].map(&:text) }).to eq([['a'], [], ['b']])
    end
  end

  it 'captures screens that can only be rendered as still images' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 2)
    session.record('first')
    lines = session.capture('shot')
    session.record(' second')

    expect(session.captures).to eq('shot' => ['first'])
    expect(session.render_config(theme: 'macos', lines: lines).lines.map(&:output)).to eq(['first'])
    expect { session.render_config(theme: 'macos', animated: true, lines: lines) }
      .to raise_error(Shellfie::ValidationError, /cannot be rendered as animations/)
  end

  it 'limits terminal dimensions and the text of all snapshots' do
    [[0, 1], [501, 1], [1, 0], [1, 201], ['80', 24], [80, '24']].each do |columns, rows|
      expect { Shellfie::Session::Recording.new(columns: columns, rows: rows) }
        .to raise_error(Shellfie::ParseError, 'Invalid session dimensions'), [columns, rows].inspect
    end
    [[1, 1], [500, 200]].each { |columns, rows| Shellfie::Session::Recording.new(columns: columns, rows: rows) }

    full = Array.new(21) { { text: "\e[H#{'x' * 100_000}", delay: 1, visible: true } }
    build = ->(count) { Shellfie::Session::Recording.new(columns: 500, rows: 200, events: full.first(count)).editable_config }
    expect(build.call(20)['frames'].size).to eq(20)
    expect(build.call(21)['frames'].size).to be_between(10, 20)
  end

  it 'renders terminal overwrites as screen snapshots and preserves ANSI style' do
    session = Shellfie::Session::Recording.new(columns: 20, rows: 4)
    session.record("\e[31mprogress 0%\e[0m\r", delay: 0.1)
    session.record("progress 1%\r", delay: 0.1)

    config = session.render_config(theme: 'macos', animated: true)
    frames = Shellfie::Animation::FrameBuilder.new(config).build

    expect(session.screen.to_s).to eq('progress 1%')
    expect(frames.last[:lines].map(&:output)).to eq(['progress 1%'])
    expect(config.frames.first.screen.join).to include("\e[31m")
  end

  it 'uses fewer frames for long sessions, which still show the same time and last screen' do
    { 501 => 'x', 400 => 'long line ' * 49 }.each do |size, text|
      events = Array.new(size) { |index| { text: "\r#{index}#{text}", delay: 0.05, visible: true } }
      session = Shellfie::Session::Recording.new(columns: 500, rows: 20, events: [{ text: 'hidden', delay: 9, visible: false }, *events])
      limits = Shellfie::Config::DEFAULTS[:limits]
      stub_const('Shellfie::Config::DEFAULTS', Shellfie::Config::DEFAULTS.merge(limits: limits.merge(max_characters: 100_000)))

      frames = session.render_config(theme: 'macos', animated: true).frames
      expect(frames.size).to be_between(100, 499)
      expect(frames.sum(&:delay)).to eq(size * 50)
      expect(frames.last.screen.first).to start_with((size - 1).to_s)
      expect(session.editable_config['frames'].size).to eq(frames.size)
    end
  end
end
