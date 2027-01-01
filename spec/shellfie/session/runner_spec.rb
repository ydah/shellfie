# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/session/config'
require 'shellfie/session/runner'
require 'tempfile'

RSpec.describe 'loading the session runner' do
  it 'does not require PTY support until a live session starts' do
    script = <<~'RUBY'
      module Kernel
        alias shellfie_require require

        def require(path)
          raise LoadError if path == 'pty'

          shellfie_require(path)
        end
      end

      require 'shellfie/session/runner'
    RUBY

    _output, error, status = Open3.capture3(Gem.ruby, '-Ilib', '-e', script)

    expect(status).to be_success, error
  end
end

unless Gem.win_platform?
  RSpec.describe Shellfie::Session::Runner do
    it 'types, executes, waits, asserts, captures, and redacts a PTY session' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', columns: 80, rows: 10, timeout: 5 },
          redact: ['secret'],
          steps: [
            { run: 'printf hidden', visibility: 'hidden' },
            { type: "printf 'secret-ok'", speed: '1000cps' },
            { key: 'enter' },
            { wait: { screen: 'REDACTED.*-ok', timeout: '2s' } },
            { expect: { screen_contains: '[REDACTED]-ok', exit_status: 0 } },
            { capture: 'done' }
          ]
        }
      )

      session = described_class.new(config).run

      expect(session.screen.to_s).to include('[REDACTED]-ok')
      expect(session.screen.to_s).not_to include('hidden')
      expect(session.captures['done']).not_to be_empty
    end

    %w[sh bash zsh dash ksh].each do |shell|
      it "shows a prompt before every visible command like a terminal with #{shell}" do
        path = ENV.fetch('PATH').split(File::PATH_SEPARATOR).map { |directory| File.join(directory, shell) }.find { |file| File.executable?(file) }
        skip "#{shell} is not installed" unless path

        config = Shellfie::Session::Config.new(
          {
            version: 2,
            terminal: { shell: path, columns: 30, rows: 20, timeout: 5, prompt: '$ ' },
            steps: [
              { run: 'echo setup' },
              { run: 'echo one', visibility: 'visible' },
              { run: 'echo hidden' },
              { type: 'echo two; echo a-long-argument', speed: '1000cps' },
              { key: 'enter' },
              { type: 'sleep 0.2; echo late', speed: '1000cps' },
              { key: 'enter', async: true },
              { wait: { exit: true, timeout: '5s' } },
              { run: 'false', visibility: 'visible' }
            ]
          }
        )

        session = described_class.new(config).run

        expect(session.screen.lines.map(&:rstrip).join("\n")).to eq(<<~SCREEN.chomp)
          $ echo one
          one
          $ echo two; echo a-long-argume
          nt
          two
          a-long-argument
          $ sleep 0.2; echo late
          late
          $ false
          $
        SCREEN
        expect(session.exit_status).to eq(1)
      end
    end

    it 'asks for the exit status only after the prompt, and also when the prompt has changed' do
      runner = described_class.new(session_config([{ run: 'sleep 0.3; (exit 3)', visibility: 'visible' },
                                                   { run: "PS1='> '" }, { run: '(exit 4)' }]))
      before = []
      allow(runner).to receive(:start_pty).and_wrap_original do |start|
        start.call
        slave = runner.instance_variable_get(:@slave)
        allow(slave).to receive(:write).and_wrap_original do |write, text|
          before << runner.instance_variable_get(:@buffer).lines.last if text.include?('__SF_')
          write.call(text)
        end
      end

      expect(runner.run.events.map { |event| event[:status] }).to eq([3, 0, 4])
      expect(before.first).to match(/\$ \e\]9;\h+\a\z/)
      expect(before.last).to end_with('> ')
    end

    it 'waits until the shell has turned the echo of the terminal off, but not forever' do
      runner = offline_runner
      terminal = instance_double(IO)
      allow(terminal).to receive(:echo?).and_return(true, true, false)
      runner.instance_variable_set(:@slave, terminal)
      runner.send(:wait_for_line_editor)
      expect(terminal).not_to have_received(:echo?)

      runner.instance_variable_set(:@line_editor, true)
      runner.send(:wait_for_line_editor)
      expect(terminal).to have_received(:echo?).exactly(3).times
      allow(terminal).to receive(:echo?).and_return(true)
      expect { runner.send(:wait_for_line_editor) }.to(change { Process.clock_gettime(Process::CLOCK_MONOTONIC) }.by(be_between(0.2, 2)))
    end

    it 'records typed text at its speed, in frames that are long enough to show' do
      typed = lambda do |text, speed, **options|
        events = run_session([{ type: text, speed: speed }], **options).events
        [events.map { |event| event[:text] }, events.map { |event| event[:delay].round(3) }]
      end

      texts, delays = typed.call('ab 日本', '20cps')
      expect(texts.join).to end_with('ab 日本')
      expect([texts.size, delays]).to eq([5, [0.05] * 5])
      expect(typed.call('a' * 90, '100cps').last).to eq([0.04] * 22 + [0.02])
      # Text to redact is never visible in part.
      expect(typed.call('my secret', '50cps', redact: ['secret']).first.join).to end_with('my [REDACTED]')
    end

    it 'redacts text whose style changes, or that several steps print' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', columns: 80, rows: 10, timeout: 5 },
          redact: ['hunter2'],
          steps: [
            { run: "printf 'a h\\165n\\033[31mter2\\033[0m b\\n'", visibility: 'visible' },
            { capture: 'styled' },
            { type: "printf 'h\\165n'; sleep 0.4; printf 't\\145r2 c'", speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { screen: 'hun', timeout: '2s' } },
            { wait: { exit: true, timeout: '2s' } }
          ]
        }
      )

      session = described_class.new(config).run

      expect(session.captures['styled'].join("\n")).to include("a ***\e[31m****\e[0m b")
      expect(session.screen.to_s).to include('a ******* b', ' c')
      expect(session.screen.to_s.lines.grep_v(/printf/).join).not_to match(/hun|ter2/)
      expect(session.exit_status).to eq(0)
    end

    it 'waits on live asynchronous output and then collects the exit status' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', columns: 80, rows: 10, timeout: 5 },
          steps: [
            { type: 'printf ready; sleep 0.1; printf done', speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { screen: 'ready.*done', timeout: '2s' } },
            { wait: { stable: '50ms', timeout: '2s' } },
            { wait: { exit: true, timeout: '2s' } },
            { expect: { screen_contains: 'done', exit_status: 0 } }
          ]
        }
      )

      session = described_class.new(config).run

      expect(session.screen.to_s).to include('ready', 'done')
      expect(session.exit_status).to eq(0)
    end

    it 'matches line waits and elapsed assertions' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', columns: 80, rows: 10, timeout: 2, total_timeout: 5 },
          steps: [
            { type: "printf 'first\\nsecond\\n'", speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { line: '^second$', timeout: '2s' } },
            { wait: { exit: true, timeout: '2s' } },
            { expect: { line: '\\Afirst\\z', elapsed_under: '5s' } }
          ]
        }
      )

      expect(described_class.new(config).run.screen.to_s).to include('second')
    end

    it 'waits for the configured shell prompt' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', columns: 80, rows: 10, timeout: 2, prompt: 'READY> ' },
          steps: [
            { type: 'printf done', speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { prompt: true, timeout: '2s' } },
            { wait: { exit: true, timeout: '2s' } }
          ]
        }
      )

      expect(described_class.new(config).run.screen.to_s).to include('done', 'READY>')
    end

    it 'does not confuse prompt-like program output with a prompt' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2, prompt: '$ ' },
          steps: [
            { type: "printf '$ '; sleep 1", speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { prompt: true, timeout: '100ms' } }
          ]
        }
      )

      expect { described_class.new(config).run }.to raise_error(Shellfie::ExecutionError, /Timed out/)
    end

    it 'does not confuse an exported prompt marker with prompt completion' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [
            { type: 'env; sleep 1', speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { prompt: true, timeout: '100ms' } }
          ]
        }
      )

      expect { described_class.new(config).run }.to raise_error(Shellfie::ExecutionError, /Timed out/)
    end

    it 'does not accept a copied prompt while a foreground process is running' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [
            { type: 'printf "$PS1"; sleep 1', speed: '1000cps' },
            { key: 'enter', async: true },
            { wait: { prompt: true, timeout: '100ms' } }
          ]
        }
      )

      expect { described_class.new(config).run }.to raise_error(Shellfie::ExecutionError, /Timed out/)
    end

    it 'sets the configured PTY dimensions' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', rows: 17, columns: 123, timeout: 2 },
          steps: [{ run: 'stty size', visibility: 'visible' }]
        }
      )

      expect(described_class.new(config).run.screen.to_s).to include('17 123')
    end

    it 'records repeated key delays for offline animation' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [{ key: 'enter', count: 3, delay: '20ms', async: true }]
        }
      )

      events = described_class.new(config).run.events
      expect(events.size).to eq(3)
      expect(events.map { |event| event[:delay] }).to eq([0.02, 0.02, 0.03])
    end

    it 'flushes asynchronous output before recording a later key' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [
            { type: 'sleep 0.05; printf LOST', speed: '1000cps' },
            { key: 'enter', async: true },
            { sleep: '100ms' },
            { key: 'x' },
            { key: 'backspace' },
            { wait: { exit: true, timeout: '2s' } }
          ]
        }
      )

      expect(described_class.new(config).run.screen.to_s).to include('LOST')
    end

    it 'flushes asynchronous output before later typing' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [
            { type: 'sleep 0.05; printf LOST', speed: '1000cps' },
            { key: 'enter', async: true },
            { sleep: '100ms' },
            { type: 'x', speed: '1000cps' },
            { key: 'backspace' },
            { wait: { exit: true, timeout: '2s' } }
          ]
        }
      )

      expect(described_class.new(config).run.screen.to_s).to include('LOST')
    end

    it 'keeps no-echo key delays in offline frames' do
      session = Shellfie::Session::Recording.new(
        columns: 20, rows: 2,
        events: [{ text: '', delay: 0.2, visible: true }, { text: 'done', delay: 0.03, visible: true }]
      )

      expect(session.editable_config['frames'].map { |frame| frame['delay'] }).to eq([200, 30])
    end

    it 'records explicit sleeps as deterministic timeline pauses' do
      config = Shellfie::Session::Config.new(
        { version: 2, terminal: { shell: '/bin/sh', timeout: 2 }, steps: [{ sleep: '20ms' }] }
      )

      expect(described_class.new(config).run.editable_config['frames'].map { |frame| frame['delay'] }).to eq([20])
    end

    it 'removes its private prompt marker from recorded events' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [{ key: 'enter', async: true }, { wait: { prompt: true, timeout: '1s' } }]
        }
      )

      recorded = described_class.new(config).run.events.map { |event| event[:text] }.join
      expect(recorded).not_to include("\e]9;")
    end

    it 'replaces its private home directory in recorded output' do
      config = Shellfie::Session::Config.new(
        { version: 2, terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [{ run: 'printf "$HOME"', visibility: 'visible' }] }
      )

      recorded = described_class.new(config).run.events.map { |event| event[:text] }.join
      expect(recorded).to include('~')
      expect(recorded).not_to include('shellfie-home')
    end

    it 'encodes modified character and navigation keys' do
      runner = described_class.new(Shellfie::Session::Config.new({ version: 2, steps: [] }))

      expect(runner.send(:fetch_key_sequence, 'ctrl-c')).to eq("\x03")
      expect(runner.send(:fetch_key_sequence, 'alt-x')).to eq("\ex")
      expect(runner.send(:fetch_key_sequence, 'ctrl-shift-up')).to eq("\e[1;6A")
    end

    it 'honors a deleted PATH during requirement checks' do
      config = Shellfie::Session::Config.new({ version: 2, terminal: { env: { 'PATH' => nil } }, requires: ['ruby'],
                                             steps: [] })

      expect { described_class.new(config).run }.to raise_error(Shellfie::DependencyError, /ruby/)
    end

    it 'runs a command in its step working directory and checks a text golden' do
      Dir.mktmpdir do |dir|
        subdir = File.join(dir, 'subdir')
        Dir.mkdir(subdir)
        config = Shellfie::Session::Config.new(
          {
            version: 2,
            terminal: { shell: '/bin/sh', cwd: dir, columns: 200, rows: 10, timeout: 2 },
            steps: [{ run: 'pwd', cwd: 'subdir', visibility: 'visible' }]
          },
          path: File.join(dir, 'session.yml')
        )

        expect(described_class.new(config).run.screen.to_s).to include(subdir)

        File.write(File.join(dir, 'expected.txt'), "expected\n")
        runner = described_class.new(config)
        runner.instance_variable_set(:@session, Shellfie::Session::Recording.new(columns: 20, rows: 2))
        runner.instance_variable_get(:@session).record('expected')
        expect { runner.send(:expect_condition, { golden: 'expected.txt' }) }.not_to raise_error
      end
    end

    it 'rejects working directories outside the session root when configured' do
      Dir.mktmpdir do |dir|
        root = File.join(dir, 'root')
        outside = File.join(dir, 'outside')
        Dir.mkdir(root)
        Dir.mkdir(outside)
        config = Shellfie::Session::Config.new(
          { version: 2, terminal: { cwd: '..', cwd_policy: 'root' }, steps: [] },
          path: File.join(root, 'session.yml')
        )

        expect { described_class.new(config).send(:validate_working_directories) }
          .to raise_error(Shellfie::FileSystemError, /escapes the session root/)

        File.symlink(outside, File.join(root, 'escape'))
        config = Shellfie::Session::Config.new(
          { version: 2, terminal: { cwd_policy: 'root' }, steps: [{ run: 'pwd', cwd: 'escape' }] },
          path: File.join(root, 'session.yml')
        )
        expect { described_class.new(config).send(:validate_working_directories) }
          .to raise_error(Shellfie::FileSystemError, /escapes the session root/)
      end
    end

    it 'preserves command output that has no trailing newline' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', columns: 80, rows: 10, timeout: 2 },
          steps: [{ run: 'printf UNIQUE', visibility: 'visible' }]
        }
      )

      session = described_class.new(config).run

      expect(session.screen.to_s.scan('UNIQUE').size).to eq(2)
    end

    it 'waits for a slow shell to start before typing' do
      Dir.mktmpdir do |dir|
        shell = File.join(dir, 'sh')
        File.write(shell, "#!/bin/sh\nsleep 0.5\nexec /bin/sh \"$@\"\n", perm: 0o755)
        config = Shellfie::Session::Config.new(
          { version: 2, terminal: { shell: shell, columns: 80, rows: 10, timeout: 5 },
            steps: [{ run: 'printf UNIQUE', visibility: 'visible' }] }
        )

        expect(described_class.new(config).run.screen.to_s.scan('UNIQUE').size).to eq(2)
      end
    end

    it 'replaces invalid terminal bytes instead of timing out' do
      config = Shellfie::Session::Config.new(
        { version: 2, terminal: { shell: '/bin/sh', timeout: 2 },
          steps: [{ run: "printf '\\377'", visibility: 'visible' }] }
      )

      expect(described_class.new(config).run.screen.to_s).to include('�')
    end

    it 'surfaces rejected terminal graphics from the PTY reader' do
      config = Shellfie::Session::Config.new(
        {
          version: 2,
          terminal: { shell: '/bin/sh', timeout: 2 },
          render: { window: { graphics_policy: 'error' } },
          steps: [{ run: "printf '\\033PqSIXEL\\033\\\\'", visibility: 'visible' }]
        }
      )

      expect { described_class.new(config).run }.to raise_error(Shellfie::ValidationError, /Terminal graphics/)
    end

    it 'carries incomplete UTF-8 characters across terminal chunks' do
      runner = described_class.new(Shellfie::Session::Config.new({ version: 2, steps: [] }))
      bytes = '界'.b

      expect(runner.send(:decode_terminal_bytes, bytes.byteslice(0, 2))).to eq('')
      expect(runner.send(:decode_terminal_bytes, bytes.byteslice(2, 1))).to eq('界')
    end

    it 'terminates background processes left by the shell' do
      pid_file = Tempfile.new('shellfie-child-pid')
      pid_file.close
      command = "sh -c 'trap \"\" HUP TERM; sleep 30' & echo $! > #{pid_file.path}"
      config = Shellfie::Session::Config.new(
        { version: 2, terminal: { shell: '/bin/sh', timeout: 2 }, steps: [{ run: command }] }
      )

      runner = described_class.new(config)
      runner.run
      child_pid = Integer(File.read(pid_file.path).strip)

      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 2.5
      while child_pid && Process.clock_gettime(Process::CLOCK_MONOTONIC) < deadline
        child_pid = nil unless runner.send(:process_exists?, child_pid)
        sleep(0.01) if child_pid
      end
      expect(child_pid).to be_nil
    ensure
      begin
        Process.kill('KILL', child_pid) if child_pid
      rescue Errno::ESRCH
        nil
      end
      pid_file&.close!
    end

    it 'bounds pathological regular expression evaluation' do
      config = Shellfie::Session::Config.new({ version: 2, steps: [] })
      runner = described_class.new(config)
      pattern = Object.new
      pattern.define_singleton_method(:match) { |_text| sleep(1) }

      expect { runner.send(:regex_match, pattern, 'input') }
        .to raise_error(Shellfie::ExecutionError, /Regular expression/)
    end

    def session_config(steps = [], path: nil, **options)
      terminal = { shell: '/bin/sh', columns: 80, rows: 10, timeout: 5 }.merge(options.delete(:terminal) || {})
      Shellfie::Session::Config.new({ version: 2, terminal: terminal, steps: steps, **options }, path: path)
    end

    def run_session(steps, **options)
      described_class.new(session_config(steps, **options)).run
    end

    # A runner that reads from +output+ instead of a shell.
    def offline_runner(output = '', **options)
      described_class.new(session_config([], **options)).tap do |runner|
        runner.send(:prepare_terminal_buffer)
        { :@live_screen => runner.send(:new_terminal_screen), :@recorded_offset => 0, :@prompt_wait_offset => 0,
          :@prompt_marker => 'marker', :@started_at => Process.clock_gettime(Process::CLOCK_MONOTONIC),
          :@session => Shellfie::Session::Recording.new(columns: 80, rows: 10) }
          .each { |name, value| runner.instance_variable_set(name, value) }
        runner.send(:append_terminal_chunk, output)
      end
    end

    def elapsed
      started_at = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      yield
      Process.clock_gettime(Process::CLOCK_MONOTONIC) - started_at
    end

    it 'stops a session that exceeds its total timeout' do
      expect { run_session([{ sleep: '10s' }], terminal: { total_timeout: '500ms' }) }
        .to raise_error(Shellfie::ExecutionError, 'Session exceeded total timeout of 0.5s')
    end

    it 'reports missing shells, PTY support, and directories before running anything' do
      expect { run_session([], terminal: { shell: '/missing/sh' }) }
        .to raise_error(Shellfie::DependencyError, 'Shell not found: /missing/sh')
      expect { run_session([], terminal: { cwd: '/missing/directory' }) }
        .to raise_error(Shellfie::FileSystemError, 'Working directory not found: /missing/directory')
      expect { run_session([{ run: 'true', cwd: '/missing/step' }]) }
        .to raise_error(Shellfie::FileSystemError, 'Working directory not found: /missing/step')
      hide_const('PTY')
      expect { run_session([]) }.to raise_error(Shellfie::DependencyError, /PTY is not available/)
    end

    it 'hides the environment of the calling process from the shell' do
      ENV['SHELLFIE_SPEC_VALUE'] = 'leaked'

      screen = run_session([{ run: 'env', visibility: 'visible' }], terminal: { rows: 40 }).screen.to_s
      expect(screen).to include('TERM=xterm-256color')
      expect(screen).not_to include('leaked')
    ensure
      ENV.delete('SHELLFIE_SPEC_VALUE')
    end

    it 'records asynchronous commands and hides synchronous ones by default' do
      session = run_session([{ run: 'sleep 0.3; echo late', async: true }, { wait: { line: '\Alate\z' } },
                             { run: 'echo quiet' }, { wait: { exit: true } }])

      expect(session.screen.lines).to include('late')
      expect(session.screen.to_s).not_to include('quiet')
    end

    it 'records steps between hide and show as hidden' do
      steps = ['hide', { run: 'echo first', visibility: 'visible' }, 'show', { run: 'echo second', visibility: 'visible' }]

      session = run_session(steps)
      expect(session.events.map { |event| event[:visible] }).to eq([false, true])
      expect(session.screen.to_s).to include('second')
      expect(session.screen.to_s).not_to include('first')
    end

    it 'collects the exit status after the last of several delayed enter keys' do
      session = run_session([{ type: 'false', speed: '1000cps' }, { key: 'enter', count: 2, delay: '20ms' },
                             { type: '(exit 3)', speed: '1000cps' }, { key: 'enter', delay: '20ms' }])

      expect(session.events.map { |event| event[:delay].round(3) }).to eq([0.005, 0.02, 0.1, 0.008, 0.1])
      expect(session.exit_status).to eq(3)
    end

    it 'removes the private home directory when the session ends' do
      runner = described_class.new(session_config([{ run: 'touch "$HOME/file"' }]))
      runner.run

      expect(runner.instance_variable_get(:@session_home)).to match(/shellfie-home/)
      expect(File).not_to exist(runner.instance_variable_get(:@session_home))
    end

    it 'fails when an expectation does not hold' do
      Dir.mktmpdir do |dir|
        limit = described_class::MAX_GOLDEN_BYTES
        { 'other.txt' => "other\n", 'full.txt' => 'x' * limit, 'large.txt' => 'x' * (limit + 1) }
          .each { |name, content| File.write(File.join(dir, name), content) }
        File.write(File.join(dir, 'empty.txt'), '')
        runner = offline_runner(path: File.join(dir, 'session.yml'))
        runner.instance_variable_get(:@session).record("ready\r\ndone", status: 1)

        [
          [{ screen_contains: 'missing' }, 'Expected screen to contain "missing"'],
          ['missing', 'Expected screen to contain "missing"'],
          [{ screen: '^missing' }, 'Expected screen to match "^missing"'],
          [{ line: '\Aready\ndone' }, /Expected a line to match/],
          [{ exit_status: 0 }, 'Expected exit status 0, got 1'],
          [{ golden: 'other.txt' }, 'Text golden mismatch: other.txt'],
          [{ golden: 'full.txt' }, 'Text golden mismatch: full.txt'],
          [{ golden: 'large.txt' }, /Text golden is too large/],
          [{ golden: 'empty.txt' }, 'Text golden mismatch: empty.txt'],
          [{ golden: 'missing.txt' }, 'Text golden not found: missing.txt'],
          [{ cursor_row: 0 }, 'Expected cursor row 0, got 1'],
          [{ cursor_column: 5 }, 'Expected cursor column 5, got 4'],
          [{ elapsed_over: '60s' }, /\AExpected elapsed time over 60s, got \d\.\d{1,3}s\z/],
          [{ elapsed_under: '0ms' }, /\AExpected elapsed time under 0ms, got \d\.\d{1,3}s\z/],
          [{ screen: '(' }, /Invalid expect pattern/]
        ].each do |condition, message|
          expect { runner.send(:expect_condition, condition) }.to raise_error(Shellfie::Error, message), condition.inspect
        end
      end
    end

    it 'accepts expectations that hold' do
      runner = offline_runner
      runner.instance_variable_get(:@session).record("ready\r\ndone", status: 1)

      ['done', { screen_contains: 'ready' }, { screen: 'ready\ndone' }, { line: '\Adone\z' }, { exit_status: 1 },
       { cursor_row: 1, cursor_column: 4 }, { elapsed_over: '0ms' }, { elapsed_under: '60s' }].each do |condition|
        expect { runner.send(:expect_condition, condition) }.not_to raise_error
      end
    end

    it 'waits for screens and lines and reports conditions that never hold' do
      runner = offline_runner("ready\r\ndone")

      expect(runner.send(:wait_condition, 'ready\ndone', timeout: 1)).to be_truthy
      expect(runner.send(:wait_condition, { line: '\Adone\z' }, timeout: 1)).to be_truthy
      expect { runner.send(:wait_condition, { line: 'ready\ndone' }, timeout: '50ms') }
        .to raise_error(Shellfie::ExecutionError, /Timed out after 0.05s waiting for/)
      expect { runner.send(:wait_condition, { screen: 'missing', timeout: '30ms' }, timeout: 5) }
        .to raise_error(Shellfie::ExecutionError, /Timed out after 0.03s/)
      expect { runner.send(:wait_condition, { timeout: '1s' }, timeout: 1) }
        .to raise_error(Shellfie::ValidationError, 'wait requires screen or line')
      expect { runner.send(:wait_condition, '(', timeout: 1) }
        .to raise_error(Shellfie::ValidationError, /Invalid wait pattern/)
    end

    it 'waits until the screen stops changing' do
      runner = offline_runner('ready')
      expect(elapsed { runner.send(:wait_for_stable, 0.1, timeout: 5) }).to be_between(0.1, 3)

      writer = Thread.new { 5.times { |index| sleep(0.05) && runner.send(:append_terminal_chunk, index.to_s) } }
      runner.send(:wait_for_stable, 0.5, timeout: 10)
      expect(runner.send(:live_screen_text)).to eq('ready01234')
      writer.join

      busy = Thread.new { loop { sleep(0.01) && runner.send(:append_terminal_chunk, "\e[H#{rand}") } }
      expect { runner.send(:wait_for_stable, 1, timeout: 0.3) }
        .to raise_error(Shellfie::ExecutionError, 'Timed out after 0.3s waiting for a stable screen')
    ensure
      busy&.kill
    end

    it 'waits for the first prompt only in shells that print the marker' do
      runner = offline_runner(terminal: { shell: '/usr/bin/fish', timeout: 3 })
      expect(elapsed { runner.send(:wait_for_first_prompt) }).to be < 1

      runner = offline_runner(terminal: { shell: '/bin/bash', timeout: '200ms' })
      expect(elapsed { runner.send(:wait_for_first_prompt) }).to be_between(0.2, 2)
    end

    it 'stops reading when the output grows too large' do
      stub_const("#{described_class}::MAX_OUTPUT_BYTES", 10)
      runner = offline_runner('123456')

      runner.send(:append_terminal_chunk, '7890')
      expect { runner.send(:raise_reader_error) }.not_to raise_error
      runner.send(:append_terminal_chunk, '1')
      expect { runner.send(:raise_reader_error) }.to raise_error(Shellfie::ResourceLimitError, /exceeded 10 bytes/)
      expect { runner.send(:wait_for_quiet, 0.01) }.to raise_error(Shellfie::ResourceLimitError)
      expect { runner.send(:wait_for_stable, 0.01, timeout: 1) }.to raise_error(Shellfie::ResourceLimitError)
    end

    it 'records pending output once before captures and visibility changes' do
      runner = offline_runner('first')
      session = runner.instance_variable_get(:@session)

      runner.send(:capture, 'shot')
      runner.send(:change_visibility, false)
      runner.send(:append_terminal_chunk, 'second')
      runner.send(:change_visibility, true)
      expect(session.events.map { |event| event.values_at(:text, :visible) }).to eq([['first', true], ['', false]])
      expect(session.captures).to have_key('shot')
    end

    it 'keeps only an unfinished UTF-8 character for the next chunk' do
      runner = offline_runner
      { 'é' => 1, '界' => 2, '👍' => 3 }.each do |character, pending|
        (1..pending).each do |size|
          expect(runner.send(:decode_terminal_bytes, "a#{character.byteslice(0, size)}")).to eq('a')
          expect(runner.send(:decode_terminal_bytes, "#{character.byteslice(size..)}b")).to eq("#{character}b")
        end
      end
      ["\x80", "\xc1", "\xf5", "\xe7\x95\x8c", "\xc3a", "\xff"].each do |bytes|
        expect(runner.send(:decode_terminal_bytes, bytes)).to eq(bytes.dup.force_encoding('UTF-8').scrub), bytes.inspect
      end
      runner.send(:decode_terminal_bytes, "\xe7")
      expect(runner.send(:decode_terminal_bytes, '', final: true)).to eq("\ufffd")
    end

    it 'encodes every supported key' do
      runner = offline_runner
      { 'Enter' => "\r", 'a' => 'a', 'shift-a' => 'A', 'ctrl-a' => "\x01", 'ctrl-alt-a' => "\e\x01", 'meta-x' => "\ex",
        'shift-up' => "\e[1;2A", 'alt-down' => "\e[1;3B", 'ctrl-right' => "\e[1;5C", 'meta-left' => "\e[1;9D",
        'ctrl-home' => "\e[1;5H", 'shift-alt-ctrl-meta-end' => "\e[1;16F", 'shift-insert' => "\e[2;2~",
        'ctrl-delete' => "\e[3;5~", 'alt-pageup' => "\e[5;3~", 'meta-pagedown' => "\e[6;9~", 'shift-tab' => "\e[Z" }
        .each { |name, sequence| expect(runner.send(:fetch_key_sequence, name)).to eq(sequence), name }
      %w[super-x super-up ctrl-enter f13 hyper].each do |name|
        expect { runner.send(:fetch_key_sequence, name) }.to raise_error(Shellfie::ValidationError, "Unsupported key: #{name}")
      end
    end

    it 'starts each shell without its startup files' do
      runner = offline_runner
      { '/bin/bash' => %w[--noprofile --norc -i], 'zsh' => %w[-f -i], 'fish' => %w[--no-config -i],
        'pwsh' => %w[-NoLogo -NoProfile -NoExit], 'powershell' => %w[-NoLogo -NoProfile -NoExit], 'cmd.exe' => %w[/Q /K],
        'nu' => %w[--no-config-file], '/bin/sh' => %w[-i] }
        .each { |shell, arguments| expect(runner.send(:shell_arguments, shell)).to eq(arguments), shell }
    end

    it 'converts durations and typing speeds' do
      runner = offline_runner
      { '1.5s' => 1.5, '250ms' => 0.25, 2 => 2.0, '9' * 32 => ('9' * 32).to_f }
        .each { |value, seconds| expect(runner.send(:parse_duration, value)).to eq(seconds), value.to_s }
      expect { runner.send(:parse_duration, 'soon') }.to raise_error(Shellfie::ValidationError, 'Invalid duration: soon')
      expect { runner.send(:parse_duration, '9' * 33) }.to raise_error(Shellfie::ValidationError, 'Duration is too large')
      expect(['20cps', '0.5cps', nil, '0cps'].map { |value| runner.send(:typing_delay, value) })
        .to eq([0.05, 2.0, 1 / 30.0, 1 / 30.0])
    end

    it 'finds commands in the PATH of the session' do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'tool'), '', perm: 0o755)
        File.write(File.join(dir, 'data'), '', perm: 0o644)
        Dir.mkdir(File.join(dir, 'folder'))
        runner = offline_runner(terminal: { env: { 'PATH' => "/missing:#{dir}" } }, path: File.join(dir, 'session.yml'))

        expect(%w[tool ./tool data ./data folder].map { |name| runner.send(:resolve_command, name) })
          .to eq([File.join(dir, 'tool'), File.join(dir, 'tool'), nil, nil, nil])
        expect(offline_runner.send(:resolve_command, 'sh')).to end_with('/sh')
      end
    end

    it 'keeps directories inside the session root' do
      Dir.mktmpdir do |dir|
        %w[root root/inside root-sibling].each { |name| Dir.mkdir(File.join(dir, name)) }
        check = lambda do |cwd, policy|
          config = session_config([], terminal: { cwd: cwd, cwd_policy: policy }, path: File.join(dir, 'root', 'session.yml'))
          described_class.new(config).send(:validate_working_directories)
        end

        expect { check.call('.', 'root') }.not_to raise_error
        expect { check.call('inside', 'root') }.not_to raise_error
        expect { check.call('../root-sibling', 'allow') }.not_to raise_error
        expect { check.call('../root-sibling', 'root') }.to raise_error(Shellfie::FileSystemError, /escapes the session root/)
      end
    end

    it 'limits the time spent on regular expressions' do
      runner = offline_runner
      expired = Process.clock_gettime(Process::CLOCK_MONOTONIC) - 1

      expect(runner.send(:line_match, /x/, 'x', deadline: expired)).to be_nil
      expect(runner.send(:line_match, /x/, 'x', deadline: expired + 60)).to be_truthy
      expect { runner.send(:with_regexp_timeout, 0.0123) { sleep(1) } }
        .to raise_error(Shellfie::ExecutionError, 'Regular expression exceeded 0.012s')
    end

    describe 'process cleanup' do
      def start_process(script)
        @process = Process.spawn('/bin/sh', '-c', script, pgroup: true)
        offline_runner.tap { |runner| runner.instance_variable_set(:@pid, @process) }
      end

      def wait_until
        deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + 5
        sleep(0.01) until yield || Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        yield
      end

      after do
        Process.kill('KILL', -@process) if @process
        Process.wait(@process) if @process
      rescue Errno::ESRCH, Errno::ECHILD, Errno::EPERM
        nil
      end

      it 'reports whether a child has exited' do
        runner = start_process('sleep 60')

        expect(runner.send(:process_exists?, @process)).to be(true)
        expect(runner.send(:process_group_exists?, @process)).to be(true)
        expect(runner.send(:process_group_alive?)).to be(true)
        expect(elapsed { expect(runner.send(:reap_child, 0.1)).to be(false) }).to be_between(0.1, 2)

        Process.kill('TERM', -@process)
        expect(runner.send(:reap_child, 5)).to be(true)
        expect(runner.send(:reap_child, 0)).to be(true)
        expect(runner.send(:process_exists?, @process)).to be(false)
        expect(wait_until { !runner.send(:process_group_exists?, @process) }).to be(true)
        expect(runner.send(:process_group_alive?)).to be(false)
      end

      it 'kills a child that ignores termination' do
        runner = start_process("trap '' TERM; while :; do sleep 0.1; done")
        sleep(0.2)

        runner.send(:force_stop_child)
        expect(runner.send(:process_exists?, @process)).to be(false)
      end

      it 'kills nested descendants that ignore termination' do
        runner = start_process("(trap '' TERM; (sleep 61; :) & wait) & wait")
        descendants = []
        expect(wait_until { (descendants = runner.send(:descendant_pids)).size >= 3 }).to be(true)

        runner.send(:terminate_descendants)
        expect(descendants.select { |pid| runner.send(:process_exists?, pid) }).to eq([])
      end

      it 'kills job groups that ignore termination' do
        runner = start_process("trap '' TERM; while :; do sleep 0.1; done")
        sleep(0.2)

        runner.send(:terminate_job_groups, [@process])
        expect(runner.send(:reap_child, 5)).to be(true)
      end
    end
  end
end
