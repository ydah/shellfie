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
      'zero columns' => { columns: 0 }, 'columns' => { columns: 501 }, 'rows' => { rows: 201 },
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

      ['[]', '{'].each do |content|
        File.write(path, content)
        expect { described_class.read(path) }.to raise_error(Shellfie::ParseError), content
      end
      expect { described_class.read(File.join(dir, 'absent.json')) }.to raise_error(Shellfie::ParseError)
    end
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

  it 'bounds session snapshots while constructing exports' do
    events = Array.new(501) { { text: "x\r", delay: 0.01, visible: true } }
    session = Shellfie::Session::Recording.new(columns: 20, rows: 4, events: events)

    expect { session.render_config(theme: 'macos', animated: true) }
      .to raise_error(Shellfie::ResourceLimitError, /session frames/)
    expect { session.editable_config }.to raise_error(Shellfie::ResourceLimitError, /session frames/)
  end
end
