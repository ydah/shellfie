# frozen_string_literal: true

require 'spec_helper'
require 'json'
require 'stringio'
require 'tmpdir'
require 'shellfie/session/runner'

RSpec.describe Shellfie::CLI do
  def shellfie(*args)
    original = [$stdout, $stderr]
    $stdout = StringIO.new
    $stderr = StringIO.new
    status = 0
    begin
      described_class.new(args).run
    rescue SystemExit => e
      status = e.status
    end
    [status, $stdout.string, $stderr.string]
  ensure
    $stdout, $stderr = original
  end

  # The times of every asciicast event; the last one keeps the final pause.
  def times(cast)
    cast.lines.drop(1).map { |line| JSON.parse(line).first }
  end

  def session(outputs: [], **options)
    File.write('session.yml', JSON.generate({ version: 2, steps: [{ run: 'ls' }, { capture: 'start' }], outputs: outputs, **options }))
  end

  let(:runs) { [] }
  let(:recording) do
    Shellfie::Session::Recording.new(columns: 20, rows: 3).tap do |recording|
      recording.record('first', delay: 0.5, status: 0)
      recording.capture('start')
      recording.record("\r\nsecond", delay: 1.5)
    end
  end

  around do |example|
    Dir.mktmpdir('shellfie-run') { |dir| Dir.chdir(dir) { example.run } }
  end

  before do
    allow(Gem).to receive(:win_platform?).and_return(false)
    allow(Shellfie::DependencyChecker).to receive_messages(ensure_imagemagick: nil, ensure_ffmpeg: nil)
    allow(Shellfie::Session::Runner).to receive(:new) do |config|
      instance_double(Shellfie::Session::Runner).tap { |runner| allow(runner).to receive(:run) { (runs << config) && recording } }
    end
  end

  {
    [%w[run], {}] => [1, 'Session configuration is required'],
    [%w[replay], {}] => [1, 'Cassette file is required'],
    [%w[run session.yml], {}] => [1, 'Output is required with -o'],
    [%w[record session.yml], {}] => [1, 'record requires --cassette PATH or --yaml PATH'],
    [%w[record session.yml --cassette -], {}] => [1, 'cannot be stdout'],
    [%w[record session.yml --yaml same --cassette ./same], {}] => [1, 'resolve to the same path'],
    [%w[record session.yml --cassette session.yml --force], {}] => [1, 'conflicts with the session configuration'],
    [%w[record session.yml --cassette old.svg], {}] => [5, 'already exists'],
    [%w[run session.yml], { outputs: [{ path: 'a.svg' }, { path: './a.svg' }] }] => [1, 'resolve to the same path'],
    [%w[run session.yml], { outputs: [{ path: 'a.svg' }, { path: 'old.svg' }] }] => [5, 'already exists'],
    [%w[run session.yml], { outputs: [{ path: 'a.gif', capture: 'start' }] }] => [1, 'cannot be rendered as animations'],
    [%w[run session.yml], { outputs: [{ path: 'a.mp4', transparent: true }] }] => [1, 'MP4 output does not support transparency'],
    [%w[run session.yml --transparent], { outputs: [{ path: 'a.mp4' }] }] => [1, 'MP4 output does not support transparency'],
    [%w[run session.yml], { outputs: [{ path: 'seq', format: 'png-sequence' }, { path: 'seq/a.svg' }] }] =>
      [1, 'conflicts with a PNG sequence directory'],
    [%w[run session.yml --force], { outputs: [{ path: 'full', format: 'png-sequence' }] }] =>
      [5, 'Refusing to replace a non-Shellfie directory'],
    [%w[run session.yml --force], { outputs: [{ path: 'full', format: 'svg' }] }] => [5, 'Output path is a directory'],
    [%w[record session.yml --cassette full --force], {}] => [5, 'Output path is a directory'],
    [%w[run -o a.cast --line-numbers -- false], {}] => [1, '--line-numbers requires a still image'],
    [%w[run ls -o a.svg], {}] => [2, 'Session file not found: ls; to run a command, use shellfie run -o PATH -- ls'],
    [%w[run session.yml -o a.jpg], {}] => [2, 'format must be one of'],
    [%w[run session.yml -o a.svg --color-scheme nope], {}] => [2, 'Invalid color_scheme'],
    [%w[run session.yml -o a.svg --yaml x.yml], {}] => [1, 'invalid option: --yaml'],
    [%w[replay old.svg -o a.svg --idle-time-limit 0], {}] => [2, 'idle time limit must be positive'],
    [%w[replay old.svg -o a.svg --from=-1], {}] => [2, 'from must not be negative']
  }.each do |(args, options), (status, message)|
    it "rejects #{args.join(' ')} #{options[:outputs]&.map { |output| output[:path] }} before running commands" do
      session(**options)
      Dir.mkdir('full')
      File.write('full/notes.txt', 'keep')
      File.write('old.svg', 'keep')
      before = Dir.glob('**/*')

      expect(shellfie(*args)).to match([status, '', include(message)])
      expect(runs).to eq([])
      expect(Dir.glob('**/*')).to eq(before)
      expect(File.read('old.svg')).to eq('keep')
    end
  end

  it 'does not run sessions on native Windows' do
    session
    allow(Gem).to receive(:win_platform?).and_return(true)
    expect(shellfie(*%w[run session.yml -o a.txt])).to match([4, '', include('not supported on native Windows')])
    expect(runs).to eq([])
  end

  it 'writes every configured output next to the session file' do
    Dir.mkdir('sub')
    session(outputs: [{ path: 'out/all.svg', scale: 2, shadow: false }, { path: 'start.txt', capture: 'start' }, { path: 'all.ansi' },
                      { path: 'move.svg', animate: true }, { path: 'all.cast' }])
    File.rename('session.yml', 'sub/session.yml')

    status, output, messages = shellfie('run', 'sub/session.yml')
    expect([status, output]).to eq([0, ''])
    written = %w[out/all.svg start.txt all.ansi move.svg all.cast].map { |path| File.join('sub', path) }
    expect(messages.lines.map { |line| File.basename(line.chomp) }).to eq(written.map { |path| File.basename(path) })
    expect(written).to all(satisfy { |path| File.file?(path) })
    expect(File.read('sub/out/all.svg')).to include('first', 'second').and(satisfy { |svg| !svg.include?('shellfie-frames') })
    expect(File.read('sub/start.txt')).to eq("first\n")
    expect(File.read('sub/move.svg')).to include('shellfie-frames')
    expect(times(File.read('sub/all.cast'))).to eq([0.0, 0.5, 2.0])

    expect(shellfie('run', 'sub/session.yml', '--force', '--quiet')).to eq([0, '', ''])
  end

  it 'reports captures the session never reached instead of rendering the whole session' do
    session(steps: [{ run: 'ls' }, { capture: 'late' }], outputs: [{ path: 'late.svg', capture: 'late' }])
    expect(shellfie('run', 'session.yml')).to match([1, '', include('Unknown capture: late')])
    expect(File).not_to exist('late.svg')
  end

  it 'prefers the output and appearance options over the session file' do
    session(outputs: [{ path: 'ignored.svg' }], theme: 'macos')
    expect(shellfie(*%w[run session.yml -o one.svg --theme ubuntu --color-scheme nord --no-header --quiet]).first).to eq(0)
    expect(File.read('one.svg')).to include('#2e3440')
    expect(File).not_to exist('ignored.svg')

    expect(shellfie(*%w[run session.yml -o - --format txt])).to eq([0, "first\nsecond\n", ''])
    status, cast, messages = shellfie(*%w[run session.yml -o - --format cast --playback-speed 2])
    expect([status, messages]).to eq([0, ''])
    expect(times(cast)).to eq([0.0, 0.25, 1.0])
    expect(shellfie(*%w[run session.yml -o move.svg --animate]).first).to eq(0)
    expect(File.read('move.svg')).to include('shellfie-frames')
  end

  it 'records cassettes and editable files that can be rendered again' do
    session
    expect(shellfie(*%w[record session.yml --cassette rec/a.json --yaml rec/b.yml]))
      .to eq([0, '', "Recorded: rec/a.json\nRecorded: rec/b.yml\n"])
    expect(shellfie(*%w[record session.yml --cassette rec/a.json --yaml rec/b.yml --force --quiet])).to eq([0, '', ''])
    expect(shellfie(*%w[run session.yml -o x.txt --cassette rec/c.json --quiet])).to eq([0, '', ''])

    runs.clear
    expect(shellfie(*%w[replay rec/a.json -o - --format txt])).to eq([0, "first\nsecond\n", ''])
    expect(shellfie(*%w[replay rec/c.json -o - --format txt])).to eq([0, "first\nsecond\n", ''])
    cast = shellfie(*%w[replay rec/a.json -o - --format cast --idle-time-limit 1])[1]
    expect(times(cast)).to eq([0.0, 0.5, 1.5])
    expect(shellfie(*%w[replay rec/a.json -o - --format txt --to 0.4])).to eq([0, "first\n", ''])
    expect(shellfie(*%w[replay rec/a.json --quiet])).to match([1, '', include('Output is required')])
    expect(shellfie(*%w[replay rec/a.json -o new.svg -o x.txt])).to match([5, '', include('already exists')])
    expect(File).not_to exist('new.svg')
    expect(shellfie(*%w[replay rec/a.json -o a.svg --theme ubuntu --color-scheme nord --background fc6,c39])).to match([0, '', /\AGenerated: /])
    expect(File.read('a.svg')).to include('#2e3440', 'stop-color="#fc6"', 'stop-color="#c39"')
    expect(shellfie(*%w[replay rec/a.json -o - --format svg --font Mine --font-size 20])[1]).to include('font-family="Mine', 'font-size="20"')
    expect(runs).to eq([])

    expect(shellfie(*%w[generate rec/b.yml -o b.txt --quiet]).first).to eq(0)
    expect(File.read('b.txt')).to include('second')
  end

  describe 'run -- COMMAND' do
    before { skip 'PTY is unavailable' unless defined?(PTY) }

    it 'renders the output of a program that sees a terminal' do
      script = 'test -t 1 && printf "\033[31mred\033[0m\n"; test -t 0 || echo "$TERM $1"'
      %w[txt cast].each do |format|
        expect(shellfie('run', '-o', '-', '--format', format, '--prompt', '% ', '--', 'echo', 'hi')[1]).to include('% echo hi')
      end
      expect(shellfie('run', '-o', 'prompt.svg', '--animate', '--prompt', '% ', '--quiet', '--', 'echo', 'hi').first).to eq(0)
      expect(File.read('prompt.svg')).to include('% echo hi').and(satisfy { |svg| !svg.include?('$ ') })
      expect(shellfie('run', '-o', 'out.svg', '--title', 'My title', '--quiet', '--', 'sh', '-c', script, 'sh', 'a b')).to eq([0, '', ''])
      expect(File.read('out.svg')).to include('My title', '>red<', 'xterm-256color a b')
      expect(shellfie('run', '-o', '-', '--format', 'txt', '--', 'echo', 'a b', '', "it's", '--quiet', '--a=b', 'HEAD~2', '~x', '日本'))
        .to eq([0, "$ echo 'a b' '' it\\'s --quiet --a=b HEAD~2 '~x' 日本\na b  it's --quiet --a=b HEAD~2 ~x 日本\n".b, ''])
    end

    it 'runs the command once for several outputs' do
      expect(shellfie('run', '-o', 'a.txt', '-o', 'b.svg', '-o', 'c.cast', '--quiet', '--', 'echo x >> runs; echo hi')).to eq([0, '', ''])
      expect(File.read('runs')).to eq("x\n")
      expect(File.read('a.txt')).to end_with("hi\n")
      expect(File.read('b.svg')).to include('>hi<')
      expect(times(File.read('c.cast'))).not_to be_empty
    end

    it 'runs a single argument in a shell and reports its failure' do
      expect(shellfie('run', '-o', '-', '--format', 'txt', '--', 'echo $((1 + 1)); exit 3'))
        .to eq([0, "$ echo $((1 + 1)); exit 3\n2\n", "Command exited with status 3\n"])
    end

    it 'shows the last screen of programs that redraw their lines and keeps the requested lines' do
      progress = 'printf "1%%\n2%%\n\033[2A\033[Jdone\n"; seq 1 9'
      expect(shellfie('run', '-o', '-', '--format', 'txt', '--head', '2', '--tail', '1', '--', 'sh', '-c', progress)[1].lines.drop(1).join)
        .to eq("done\n1\n... 7 lines omitted ...\n9\n")
      expect(shellfie('run', 'session.yml', '--tail', '1')).to eq([1, '', "Error: --tail requires a command after --\n"])
    end

    it 'types the command and plays the output with its timing in animations' do
      script = 'printf "日\346\234"; sleep 0.4; printf "\254\r\n50%%"; sleep 0.4; printf "\r\033[Kdone\n"'
      events = JSON.parse(shellfie('run', '-o', '-', '--format', 'json', '--animate', '--', script)[1])['events']
      expect(events.first).to include('prompt' => '$ ', 'type' => script)
      # A slow start adds a screen with only the command.
      expect(events.last(3).map { |event| event['screen'].last }).to eq(%w[日 50% done])
      expect(events.last(3).map { |event| event['delay'] }).to match([be > 300, be > 300, anything])

      cast = shellfie('run', '-o', '-', '--format', 'cast', '--title', 'T', '--idle-time-limit', '0.2', '--', 'echo a; sleep 0.6; echo b')[1]
      expect(JSON.parse(cast.lines.first)).to include('title' => 'T', 'width' => 100)
      output = cast.lines.drop(1).map { |line| JSON.parse(line) }
      expect(output.map(&:last).join).to eq("$ echo a; sleep 0.6; echo b\r\na\r\nb\r\n")
      expect(output.find { |event| event.last == "b\r\n" }.first).to be_between(0.15, 0.45)
    end

    it 'redacts the command and the output in every format, and warns about patterns that match nothing' do
      script = 'printf "pass h\165n"; sleep 0.3; printf "t\145r2 Ann\n"; : hunter2'
      options = ['--redact', 'hunter2', '--redact', '/\bann\b/i']
      [%w[txt], %w[json --animate], %w[cast], %w[svg], %w[svg --animate], %w[html]].each do |format, *more|
        status, output, = shellfie('run', '-o', '-', '--format', format, *more, *options, '--', script)
        expect(status).to eq(0)
        expect(output).not_to match(/hun|ter2|\bAnn\b/), format
        expect(output).to include('pass ***')
      end
      File.write('a.cast', shellfie('run', '-o', '-', '--format', 'cast', '--title', 'hunter2', '--', script)[1])
      %w[cast txt].each do |format|
        expect(shellfie('replay', 'a.cast', '-o', '-', '--format', format, *options)[1]).not_to match(/hun|ter2|\bAnn\b/)
      end

      expect(shellfie('run', '-o', '-', '--format', 'txt', '--redact', 'absent', '--', 'echo hi'))
        .to eq([0, "$ echo hi\nhi\n", "Warning: nothing to redact matches /absent/\n"])
      expect(shellfie('run', 'session.yml', '--redact', 'x')).to eq([1, '', "Error: --redact requires a command after --\n"])
      expect(shellfie('run', '-o', 'a.svg', '--redact', '/(/', '--', 'true').last).to start_with('Error: redact pattern is invalid')
    end

    it 'gives the program a terminal of the requested size' do
      size = ->(*options) { shellfie('run', '-o', '-', '--format', 'txt', *options, '--', 'stty size <&1')[1].lines.last }
      expect(size.call).to eq("40 100\n")
      expect(size.call('--columns', '200', '--rows', '5')).to eq("5 200\n")

      events = JSON.parse(shellfie('run', '-o', '-', '--format', 'json', '--animate', '--rows', '3', '--', 'seq 9')[1])['events']
      expect(events.last['screen']).to eq(%w[8 9])
      shellfie('run', '-o', 'wide.svg', '--no-shadow', '--columns', '200', '--', "printf '#{'x' * 200}'")
      expect(File.read('wide.svg')[/<svg[^>]* width="(\d+)"/, 1].to_i).to be > 200 * 8.4

      expect(shellfie('run', '-o', 'x.svg', '--columns', '501', '--', 'touch ran')).to eq([2, '', "Error: columns must be between 1 and 500\n"])
      expect(shellfie('run', 'session.yml', '--rows', '5')).to eq([1, '', "Error: --rows requires a command after --\n"])
    end

    it 'fits the window to every screen, also when one is empty' do
      expect(shellfie('run', '-o', 'out.svg', '--animate', '--quiet', '--no-shadow', '--',
                      "printf '#{'x' * 90}'; sleep 0.3; clear; sleep 0.3; echo hi")).to eq([0, '', ''])
      svg = File.read('out.svg')
      expect(svg).to include('x' * 90, '>hi<')
      expect(svg[/<svg[^>]* width="(\d+)"/, 1].to_i).to be_between(90 * 8.4, 160 * 8.4)
    end

    it 'keeps the requested lines in animations' do
      events = JSON.parse(shellfie('run', '-o', '-', '--format', 'json', '--animate', '--tail', '1', '--', 'seq 3')[1])['events']
      expect(events.last['output']).to eq("... 2 lines omitted ...\n3")
    end

    it 'keeps the output of a program that ended long before it is read' do
      allow(Process).to receive(:detach).and_wrap_original do |original, pid|
        original.call(pid).tap { sleep 1.5 }
      end
      expect(shellfie('run', '-o', '-', '--format', 'txt', '--', 'echo hi')).to eq([0, "$ echo hi\nhi\n", ''])
    end

    it 'does not wait for background processes' do
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      expect(shellfie('run', '-o', '-', '--format', 'txt', '--', 'sleep 20 & echo hi').first).to eq(0)
      expect(Process.clock_gettime(Process::CLOCK_MONOTONIC) - started).to be < 10
    end

    it 'stops the program when interrupted, also when it ignores the request' do
      script = "trap '' TERM; echo $$ > pid; while :; do sleep 0.1; done"
      main = Thread.current
      Thread.new do
        sleep 0.05 until File.size?('pid')
        main.raise(Interrupt)
      end
      expect(shellfie('run', '-o', 'out.svg', '--', script)).to eq([130, '', "Interrupted\n"])
      expect(File).not_to exist('out.svg')
      expect { Process.kill(0, Integer(File.read('pid'))) }.to raise_error(Errno::ESRCH)
    end

    it 'stops programs that print too much' do
      stub_const('Shellfie::Parser::MAX_INCLUDE_BYTES', 1_000)
      expect(shellfie('run', '-o', 'out.svg', '--', 'yes')).to eq([6, '', "Error: Command printed too much (max 1000 bytes); shorten the output with --head or --tail\n"])
      expect(File).not_to exist('out.svg')
      expect(shellfie('run', '-o', '-', '--format', 'txt', '--tail', '1', '--', 'seq 1 500')[1].lines.last).to eq("500\n")
    end

    {
      %w[-o new.svg --] => [1, 'A command is required after --'],
      %w[-- touch ran] => [1, 'Output is required'],
      %w[a.yml -o new.svg -- touch ran] => [1, 'Unexpected argument before --: a.yml'],
      %w[-o new.svg --cassette c.json -- touch ran] => [1, '--cassette requires a session file'],
      %w[-o new.svg --theme nope -- touch ran] => [2, "Invalid theme 'nope'"],
      %w[-o old.svg -- touch ran] => [5, 'already exists'],
      %w[-o new.svg -- no-such-program] => [6, 'Command not found: no-such-program']
    }.each do |args, (status, message)|
      it "rejects #{args.join(' ')} without running anything" do
        File.write('old.svg', 'keep')
        expect(shellfie('run', *args)).to match([status, '', include(message)])
        expect(Dir.children('.')).to eq(['old.svg'])
      end
    end
  end
end
