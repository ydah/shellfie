# frozen_string_literal: true

require 'json'
require 'spec_helper'
require 'shellfie/session/cassette'
require 'tmpdir'

RSpec.describe Shellfie::Terminal::Asciicast do
  def read(*records, **options)
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'demo.cast')
      File.binwrite(path, records.map { |record| "#{record.is_a?(String) ? record : JSON.generate(record)}\n" }.join)
      Shellfie::Session::Cassette.read(path, **options)
    end
  end

  let(:header) { { version: 2, width: 20, height: 3, title: 'Demo' } }

  it 'reads version 2 output with absolute times and ignores input' do
    session = read(header, [0.5, 'o', '$ '], [1.0, 'i', 'x'], [1.5, 'o', "日本\r\n"], [2.0, 'm', ''])

    expect(session.screen.lines).to eq(['$ 日本'])
    expect(session.events.map { |event| event[:delay] }).to eq([0.5, 1.0, 0.5])
    expect(session.to_h).to include(title: 'Demo', columns: 20, rows: 3)
  end

  it 'reads version 3 output with relative times, comments, resizes, and an exit status' do
    session = read({ version: 3, term: { cols: 10, rows: 2 } }, '# note', [0.0, 'o', 'a'], [1.0, 'r', '30x1'],
                   [0.5, 'o', 'b'], [0.25, 'x', '3'])

    resize = Shellfie::Terminal::Screen.method(:resize_sequence)
    expect(session.events.map { |event| event.values_at(:text, :delay) })
      .to eq([["#{resize.call(10, 2)}a", 1.0], [resize.call(30, 1), 0.5], ['b', 0.25]])
    expect(session.to_h).to include(columns: 30, rows: 2, exit_status: 3)
  end

  it 'draws every part of a recording at the size that the terminal had then, and writes the sizes again' do
    session = read(header.merge(width: 5, height: 2), [0, 'o', "abcdefg\r\n1"], [1, 'r', '8x3'], [1.5, 'o', "\r\nabcdefg"],
                   [2, 'r', '4x2'], [3, 'o', "\r\nsecret"], redaction: Shellfie::Terminal::Redaction.new([/secret/]))
    screens = ->(recording) { recording.render_config(theme: 'macos', animated: true).frames.map { |frame| [frame.screen, frame.delay] } }

    expect(screens.call(session)).to eq([[%w[fg 1], 1000], [%w[fg 1], 500], [%w[fg 1 abcdefg], 500], [%w[1 abcd], 1000], [%w[**** **], 1]])
    cast = session.asciicast
    expect(cast).not_to include('shellfie:size')
    expect(cast.lines.drop(1).map { |line| JSON.parse(line) }.select { |line| line[1] == 'r' }).to eq([[0.0, 'r', '5x2'], [1.0, 'r', '8x3'], [2.0, 'r', '4x2']])
    expect(screens.call(read(*cast.lines.map { |line| JSON.parse(line) }))).to eq(screens.call(session))
  end

  it 'reads version 1 output with delays before the text' do
    recording = { version: 1, width: 20, height: 3, duration: 3.0, title: 'Old', env: {}, stdout: [[0.5, 'a'], [2, "b\r\n"], [1, 'c']] }

    [JSON.generate(recording), JSON.pretty_generate(recording)].each do |json|
      session = read(json)
      expect(session.events.map { |event| event.values_at(:text, :delay) }).to eq([['', 0.5], ['a', 2.0], ["b\r\n", 1.0], ['c', 0.0]])
      expect(session.to_h).to include(title: 'Old', columns: 20, rows: 3)
    end
    [{ height: nil }, { stdout: ['a'] }, { stdout: [['x', 'a']] }].each do |change|
      expect { read(recording.merge(change)) }.to raise_error(Shellfie::ParseError, /Invalid asciicast recording/), change.inspect
    end
  end

  it 'reads files with a byte order mark and says which line is damaged' do
    expect(read("\uFEFF#{JSON.generate(header)}", [0, 'o', 'a']).screen.lines).to eq(['a'])
    expect { read(header, '# note', [0, 'o', 'a'], '[0.5, "o"') }
      .to raise_error(Shellfie::ParseError, 'Invalid asciicast recording: line 4 is not valid JSON')
  end

  it 'shortens idle time from the header unless a limit is given' do
    records = [header.merge(idle_time_limit: 2), [0, 'o', 'a'], [60, 'o', 'b']]

    expect(read(*records).events.first[:delay]).to eq(2)
    expect(read(*records, idle_limit: 0.5).events.first[:delay]).to eq(0.5)
  end

  it 'keeps only what is shown between two times' do
    # Adding 0.1 and 0.2 gives slightly more than 0.3.
    records = [header, [0, 'o', 'a'], [0.1, 'o', 'b'], [0.30000000000000004, 'o', 'c'], [2.0, 'o', 'd'], [5.0, 'o', 'e']]
    events = ->(**options) { read(*records, **options).events.map { |event| [event[:text], event[:delay].round(3)] } }

    expect(events.(to: 0.3)).to eq([['a', 0.1], ['b', 0.2], ['c', 0.0]])
    expect(events.(from: 0.2, to: 3)).to eq([['ab', 0.1], ['c', 1.7], ['d', 1.0]])
    expect(events.(from: 0.3)).to eq([['abc', 1.7], ['d', 3.0], ['e', 0.0]])
    expect(events.(to: 1, idle_limit: 0.5)).to eq([['a', 0.1], ['b', 0.2], ['c', 0.5], ['d', 0.2]])
    expect { events.(from: 6) }.to raise_error(Shellfie::ValidationError, '--from is after the end of the recording (5.0 seconds)')
    expect { events.(from: 2, to: 2) }.to raise_error(Shellfie::ValidationError, '--from must be before --to')
  end

  it 'joins rapid output so that long recordings fit the frame limit' do
    output = Array.new(20_000) { |index| [index * 0.01, 'o', (index % 10).to_s] }
    session = read(header, *output)

    expect(session.events.size).to be_between(400, 451)
    expect(session.events.sum { |event| event[:delay] }).to be_within(0.001).of(199.99)
    expect(session.events.map { |event| event[:text] }.join.size).to eq(20_000)
    expect(session.render_config(theme: 'macos', animated: true).frames.size).to be <= 451
  end

  it 'joins output faster than a frame rate in recordings and cassettes' do
    output = Array.new(20) { |index| [index * 0.1, 'o', "#{index} "] }
    cassette = { version: 1, title: 'Demo', columns: 80, rows: 3, captures: {}, exit_status: 0,
                 events: output.map { |_time, _kind, text| { text: text, delay: 0.1, visible: true } }
                               .insert(5, { text: 'secret', delay: 9, visible: false }) }

    { 10 => 20, 5 => 10, 1 => 2 }.each do |framerate, frames|
      [read(header.merge(width: 80), *output, [2.0, 'o', ''], framerate: framerate), read(cassette, framerate: framerate)].each do |session|
        events = session.events.reject { |event| event[:delay].zero? }
        expect(events.size).to eq(frames), framerate.to_s
        expect(events.sum { |event| event[:delay] }).to be_within(0.001).of(2)
        expect(session.screen.lines).to eq([(0..19).to_a.join(' ')])
      end
    end
  end

  it 'joins the output for still images, which show the same screen' do
    output = Array.new(30) { |index| [index * 0.5, 'o', "\e[3#{index % 8}m#{index}\r\n\e[A#{'x' * (index % 7)}\n"] }

    [{}, { to: 7.2 }, { from: 3, to: 9, idle_limit: 0.2 }].each do |options|
      still = read(header, *output, still: true, **options)
      frames = read(header, *output, **options)
      expect(still.events.size).to eq(1)
      expect(still.screen.render_lines).to eq(frames.screen.render_lines)
      expect(still.events.first[:delay]).to be_within(0.001).of(frames.events.sum { |event| event[:delay] })
    end
  end

  it 'uses fewer frames when full screens would exceed the character limit' do
    output = Array.new(1_000) { |index| [index * 0.1, 'o', "#{index} #{'x' * 90}\r\n"] }
    session = read(header.merge(width: 100, height: 200), *output)

    config = session.render_config(theme: 'macos', animated: true)
    expect(config.frames.size).to be_between(80, 200)
    expect(config.frames.sum { |frame| frame.screen.join.length }).to be_between(1_000_000, 2_000_000)
    expect(config.frames.last.screen.join).to include('999 x')
  end

  it 'round-trips its own output' do
    events = [{ text: "one\r\n", delay: 0.5 }, { text: 'two', delay: 1.0 }]
    cast = described_class.dump(columns: 20, rows: 3, title: 'Demo', events: events)

    expect(read(*cast.lines(chomp: true)).screen.lines).to eq(%w[one two])
  end

  it 'reports malformed recordings as parse errors' do
    [
      [header, ['x', 'o', 'a']], [header, '{'], [header, 5], [header, [0, 'r', 'wide']], [header, [0, 'r', '5']],
      [{ version: 2 }], [{ version: 3 }], [header.merge(width: 501)], [header, '[1e999, "o", "a"]', [0, 'o', 'b']],
      [header, [0, 'x', '999']]
    ].each do |records|
      expect { read(*records) }.to raise_error(Shellfie::ParseError), records.inspect
    end
  end
end
