# frozen_string_literal: true

require 'spec_helper'
require 'shellfie/session/config'
require 'tmpdir'

RSpec.describe Shellfie::Session::Config do
  it 'validates and normalizes version 2 sessions' do
    config = described_class.new(
      {
        version: 2,
        terminal: { shell: '/bin/sh', columns: 80, rows: 20 },
        requires: ['ruby'],
        steps: [{ type: 'echo ok', speed: '30cps' }, { key: 'enter' }, 'hide', 'show'],
        outputs: [{ path: 'out.svg', format: 'svg' }]
      }
    )

    expect(config.steps.map(&:keys)).to include([:hide], [:show])
    expect(config.outputs.first[:format]).to eq('svg')
  end

  it 'expands typed and embedded authoring variables' do
    config = described_class.new(
      {
        version: 2,
        vars: { 'command' => 'echo ok', 'columns' => 90 },
        terminal: { columns: '{{columns}}' },
        steps: [{ run: '{{command}} > {{command}}' }]
      }
    )

    expect(config.terminal[:columns]).to eq(90)
    expect(config.steps.first[:run]).to eq('echo ok > echo ok')
    expect do
      described_class.new({ version: 2, steps: [{ run: '{{missing}}' }] })
    end.to raise_error(Shellfie::ValidationError, /Undefined variable/)
  end

  it 'expands reusable and repeated steps with cycle protection' do
    config = described_class.new(
      {
        version: 2,
        step_sets: { setup: [{ run: 'echo setup' }], twice: [{ use: 'setup', repeat: 2 }] },
        steps: [{ use: 'twice' }, { key: 'x', repeat: 2 }]
      }
    )

    expect(config.steps).to eq([{ run: 'echo setup' }, { run: 'echo setup' }, { key: 'x' }, { key: 'x' }])
    expect do
      described_class.new({ version: 2, step_sets: { loop: [{ use: 'loop' }] }, steps: [{ use: 'loop' }] })
    end.to raise_error(Shellfie::ValidationError, /Circular step set/)
    expect { described_class.new({ version: 2, steps: nil }) }
      .to raise_error(Shellfie::ValidationError, /steps must be an array/)
  end

  it 'filters steps by OS, shell, Ruby, and explicit terminal environment' do
    probe = described_class.new({ version: 2, steps: [] })
    current_os = probe.send(:host_os)
    config = described_class.new(
      {
        version: 2,
        terminal: { shell: '/bin/sh', env: { 'CI' => 'true' } },
        steps: [
          { run: 'kept', if: { os: current_os, shell: 'sh', ruby: '>= 3.0', env: { 'CI' => 'true' } } },
          { run: 'dropped', if: { os: (%w[macos linux windows] - [current_os]).first } }
        ]
      }
    )

    expect(config.steps).to eq([{ run: 'kept' }])
    expect do
      described_class.new({ version: 2, steps: [{ run: 'x', if: { ruby: 'nope' } }] })
    end.to raise_error(Shellfie::ValidationError, /ruby requirement/)
  end

  it 'rejects ambiguous steps and unsafe requirement names' do
    expect do
      described_class.new({ version: 2, requires: ['ruby; rm'], steps: [{ run: 'x', type: 'y' }] })
    end.to raise_error(Shellfie::ValidationError)

    expect do
      described_class.new({ version: 2, steps: [{ type: 'x', async: true }] })
    end.to raise_error(Shellfie::ValidationError, /async/)

    expect do
      described_class.new({ version: 2, title: 123, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /title/)
    expect do
      described_class.new({ version: 2, terminal: { prompt: 123 }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /prompt/)
    expect do
      described_class.new({ version: 2, terminal: { prompt: '' }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /blank/)
    expect do
      described_class.new({ version: 2, terminal: { env: { 'PS1' => 'custom' } }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /PS1/)
    expect do
      described_class.new({ version: 2, steps: [{ wait: { screen: 123 } }] })
    end.to raise_error(Shellfie::ValidationError, /wait\.screen/)
    expect do
      described_class.new({ version: 2, steps: [{ expect: { screen_contains: 123 } }] })
    end.to raise_error(Shellfie::ValidationError, /expect\.screen_contains/)
  end

  it 'validates waits, asynchronous steps, captures, and terminal bounds' do
    expect do
      described_class.new({ version: 2, terminal: { columns: 501 }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /columns/)

    expect do
      described_class.new({ version: 2, steps: [{ wait: { screen: 'x', stable: '1s' } }] })
    end.to raise_error(Shellfie::ValidationError, /one condition/)

    config = described_class.new({
                                   version: 2,
                                   terminal: { env: { 'REMOVE_ME' => nil } },
                                   steps: [{ key: 'enter', async: true }, { capture: 'ready' }],
                                   outputs: [{ path: 'capture.svg', capture: 'ready' }]
                                 })
    expect(config.terminal[:env]).to eq('REMOVE_ME' => nil)
    expect(config.outputs.first[:capture]).to eq('ready')
  end

  it 'accepts step working directories and text goldens' do
    config = described_class.new({
                                   version: 2,
                                   steps: [{ run: 'pwd', cwd: 'subdir' }, { expect: { golden: 'expected.txt' } }]
                                 })

    expect(config.steps).to include({ run: 'pwd', cwd: 'subdir' }, { expect: { golden: 'expected.txt' } })
    expect(described_class.new({ version: 2, terminal: { cwd_policy: 'root' },
                                 steps: [] }).terminal[:cwd_policy]).to eq('root')
    expect { described_class.new({ version: 2, terminal: { cwd_policy: 'anywhere' }, steps: [] }) }
      .to raise_error(Shellfie::ValidationError, /cwd_policy/)
  end

  it 'loads reusable session scenarios with root policy' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'setup.yml'), "version: 2\nsteps:\n  - run: echo setup\n")
      path = File.join(dir, 'session.yml')
      File.write(path, "version: 2\ninclude: setup.yml\ninclude_policy: root\nsteps:\n  - run: echo main\n")

      config = described_class.parse(path)
      expect(config.steps.map { |step| step[:run] }).to eq(['echo setup', 'echo main'])
      expect(config.source_paths).to contain_exactly(File.realpath(path), File.realpath(File.join(dir, 'setup.yml')))
    end
  end

  def build(**options)
    described_class.new({ version: 2, steps: [], **options })
  end

  it 'rejects invalid settings with the name of the setting' do
    many = ->(count) { (1..count).to_h { |index| ["name#{index}", []] } }
    capture = { steps: [{ capture: 'shot' }] }
    {
      { version: 1 } => /version must be 2/, { mode: 'record' } => /mode must be run or replay/,
      { vars: [] } => /vars must be a mapping/, { vars: many.call(101) } => /at most 100 entries/,
      { vars: { 'a-b' => 1 } } => /Variable names/, { vars: { a: [1] } } => /vars.a must be a scalar/,
      { vars: { a: 'x' * 4_097 } } => /vars.a is too large/,
      { step_sets: [] } => /step_sets must be a mapping/, { step_sets: many.call(101) } => /at most 100 entries/,
      { step_sets: { 'a-b' => [] } } => /Step set names/, { step_sets: { a: 'x' } } => /step_sets.a must be an array/,
      { steps: [{ use: 'missing' }] } => /Unknown step set: missing/,
      { steps: [{ use: 'a', run: 'x' }] } => /only use and repeat/,
      { steps: [{ run: 'x', repeat: 0 }] } => /repeat must be between 1 and 10000/,
      { steps: [{ run: 'x', repeat: 10_001 }] } => /repeat must be between/,
      { steps: [{ run: 'x', repeat: '2' }] } => /repeat must be between/,
      { steps: [{ run: 'x', if: {} }] } => /must contain a condition/,
      { steps: [{ run: 'x', if: { arch: 'arm' } }] } => /Unknown step.if key/,
      { steps: [{ run: 'x', if: { os: 'beos' } }] } => /step.if.os/,
      { steps: [{ run: 'x', if: { shell: 1 } }] } => /step.if.shell must be a string/,
      { steps: [{ run: 'x', if: { ruby: 3 } }] } => /step.if.ruby must be a requirement/,
      { steps: [{ run: 'x', if: { env: 'CI' } }] } => /step.if.env must be a mapping/,
      { terminal: [] } => /Expected a mapping, got Array/, { terminal: { size: 1 } } => /Unknown terminal key/,
      { terminal: { shell: 1 }, steps: [{ run: 'x', if: { shell: 'sh' } }] } => /terminal.shell must be a string/,
      { terminal: { env: 'CI' }, steps: [{ run: 'x', if: { env: { CI: '1' } } }] } => /terminal.env must be a mapping/,
      { terminal: { cwd: 1 } } => /terminal.cwd must be a string/, { terminal: { timeout: 0 } } => /Duration must be greater/,
      { terminal: { rows: 201 } } => /rows must be at most 200/, { terminal: { env: { '1A' => 'x' } } } => /terminal.env keys/,
      { terminal: { env: { 'A' => 1 } } } => /terminal.env keys/, { terminal: { env_allowlist: ['1A'] } } => /env_allowlist/,
      { terminal: { env_allowlist: [:A] } } => /env_allowlist/, { requires: ['ruby; rm'] } => /requires/,
      { requires: [1] } => /requires/, { steps: [{ capture: 'a' }, { capture: 'a' }] } => /must be unique/,
      { steps: Array.new(101) { |index| { capture: index.to_s } } } => /Too many captures/,
      { outputs: [{ path: 'a.png', size: 1 }] } => /Unknown outputs\[0\] key/, { outputs: [{}] } => /outputs\[0\].path/,
      { outputs: [{ path: 'a.png', capture: nil }] } => /outputs\[0\].capture must be a string/,
      { **capture, outputs: [{ path: 'a.png', capture: 'other' }] } => /unknown capture: other/,
      { outputs: [{ path: 'a.bmp', format: 'bmp' }] } => /format is unsupported/,
      { outputs: [{ path: 'a.png', scale: 0 }] } => /scale must be/, { outputs: [{ path: 'a.png', scale: 4 }] } => /scale must be/,
      { outputs: [{ path: 'a.png', scale: '2' }] } => /scale must be/,
      { outputs: [{ path: 'a.gif', animate: 'yes' }] } => /outputs\[0\].animate must be true or false/,
      { redact: Array.new(101, 'x') } => /Too many redaction/, { redact: ['x' * 513] } => /at most 512 characters/,
      { redact: [1] } => /must be strings/, { redact: ['('] } => /Invalid redaction pattern/,
      { render: { widnow: {} } } => /Unknown render key/, { render: { window: 1 } } => /render.window must be a mapping/,
      { render: { font: { sise: 1 } } } => /Unknown render.font key/, { render: { headless: 'yes' } } => /render.headless/,
      { theme: 'missing' } => /Invalid theme/, { steps: [{}] } => /exactly one action/,
      { steps: [{ run: 'x', type: 'y' }] } => /exactly one action/, { steps: [{ run: 1 }] } => /steps\[0\].run must be a string/,
      { steps: [{ wait: 1 }] } => /wait must be a string or mapping/, { steps: [{ hide: false }] } => /hide must be true/,
      { steps: [{ run: 'x', timeout: 'soon' }] } => /Invalid duration: soon/,
      { steps: [{ run: 'x', visibility: 'dim' }] } => /visibility must be/, { steps: [{ run: 'x', cwd: 1 }] } => /cwd must be/,
      { steps: [{ run: 'x', async: 'yes' }] } => /async must be true or false/,
      { steps: [{ run: 'x', async: true, visibility: 'hidden' }] } => /cannot hide an asynchronous run/,
      { steps: [{ key: 'x', count: 0 }] } => /count must be/, { steps: [{ key: 'x', count: 10_001 }] } => /count must be/,
      { steps: [{ key: 'x', count: '2' }] } => /count must be/, { steps: [{ type: 'x', speed: '0.5cps' }] } => /speed must be/,
      { steps: [{ type: 'x', speed: '1001cps' }] } => /speed must be/,
      { steps: [{ type: 'x', speed: "#{'0' * 29}1cps" }] } => /speed must be/,
      { steps: [{ wait: 'x' * 513 }] } => /wait pattern must be at most 512/,
      { steps: [{ wait: { text: 'x' } }] } => /Unknown steps\[0\].wait key/, { steps: [{ wait: {} }] } => /one condition/,
      { steps: [{ wait: { stable: 'x' } }] } => /Invalid duration/,
      { steps: [{ wait: { line: 'x', timeout: 'x' } }] } => /Invalid duration/,
      { steps: [{ wait: { line: 'x' * 513 } }] } => /pattern must be at most/,
      { steps: [{ expect: { text: 'x' } }] } => /Unknown steps\[0\].expect key/,
      { steps: [{ expect: {} }] } => /expect must contain a condition/,
      { steps: [{ expect: { exit_status: 256 } }] } => /between 0 and 255/,
      { steps: [{ expect: { exit_status: -1 } }] } => /between 0 and 255/,
      { steps: [{ expect: { cursor_row: -1 } }] } => /cursor_row must be a non-negative integer/,
      { steps: [{ expect: { cursor_column: 1.5 } }] } => /cursor_column must be a non-negative integer/,
      { steps: [{ expect: { screen: 'x' * 513 } }] } => /pattern must be at most/,
      { steps: [{ expect: { line: 'x' * 513 } }] } => /pattern must be at most/,
      { steps: [{ expect: { golden: 1 } }] } => /golden must be a string/,
      { steps: [{ sleep: '86401s' }] } => /at most 86400s/, { steps: [{ sleep: '0' }] } => /greater than 0/,
      { steps: [{ sleep: '1' * 33 }] } => /finite/
    }.each do |options, message|
      expect { build(**options) }.to raise_error(Shellfie::ValidationError, message), options.inspect[0, 200]
    end
    expect { described_class.new([]) }.to raise_error(Shellfie::ValidationError, /YAML mapping/)
    expect { described_class.new({ version: 2 }) }.to raise_error(Shellfie::ValidationError, /must contain steps/)
  end

  it 'accepts values at their limits' do
    config = build(
      vars: (1..100).to_h { |index| ["name#{index}", index] }.merge('name1' => 'x' * 4_096, 'name2' => false),
      step_sets: (1..100).to_h { |index| ["set#{index}", []] },
      terminal: { columns: 500, rows: 200 },
      redact: Array.new(99, 'x') + ['x' * 512],
      outputs: [1, 3].map { |scale| { path: 'a.png', scale: scale, shadow: false } },
      render: { window: { 'width' => 700 }, headless: true },
      steps: [
        *Array.new(100) { |index| { capture: index.to_s } }, { key: 'x', count: 10_000 }, { key: 'x', count: 1 },
        *%w[1cps 1000cps].map { |speed| { type: 'x', speed: speed } }, { type: 'x', speed: "#{'0' * 28}1cps" },
        { sleep: 86_400 }, { sleep: '1ms' }, { sleep: "#{'0' * 31}1" }, { sleep: '86400000ms' }, { wait: 'x' * 512 },
        *[0, 255].map { |status| { expect: { exit_status: status } } }, { expect: { cursor_row: 0 } }
      ]
    )

    expect(config.terminal).to include(columns: 500, rows: 200, timeout: 30, cwd: '.')
    expect(config.render[:window]).to eq(width: 700)
    expect { build(terminal: { columns: 501 }) }.to raise_error(Shellfie::ValidationError, /at most 500/)
  end

  it 'limits steps before copying them' do
    sets = { step_sets: { full: [{ sleep: 1, repeat: 5_000 }] } }

    expect(build(**sets, steps: [{ use: 'full', repeat: 2 }]).steps.size).to eq(10_000)
    expect { build(**sets, steps: [{ use: 'full', repeat: 10_000 }]) }
      .to raise_error(Shellfie::ValidationError, /too many expanded steps/)
  end

  it 'counts only visible steps as events' do
    frames = Shellfie::Config::DEFAULTS[:limits][:max_frames]
    visible = [{ run: 'x', visibility: 'visible' }, { run: 'x', async: true }, { type: 'x' }, { key: 'x' },
               { wait: { exit: true } }, { wait: { 'exit' => true } }]
    hidden = [{ run: 'x' }, { sleep: 1 }, { wait: 'x' }, { wait: { line: 'x' } }, { key: 'x', count: 9, repeat: 1 }, 'hide']

    visible.each do |step|
      expect { build(steps: Array.new(frames, step)) }.not_to raise_error, step.inspect
      expect { build(steps: Array.new(frames + 1, step)) }.to raise_error(Shellfie::ValidationError, /too many events/), step.inspect
    end
    hidden.each { |step| expect { build(steps: [*Array.new(frames - 1, type: 'x'), step]) }.not_to raise_error, step.inspect }
    expect { build(steps: [{ key: 'x', count: frames + 1, delay: '1ms' }]) }.to raise_error(/too many events/)
  end

  it 'keeps steps whose conditions all hold' do
    kept = lambda do |condition|
      build(terminal: { shell: '/bin/zsh', env: { CI: 'true' } }, steps: [{ run: 'x', if: condition }]).steps.any?
    end

    { 'mingw32' => 'windows', 'darwin25' => 'macos', 'linux-gnu' => 'linux' }.each do |host, name|
      stub_const('RbConfig::CONFIG', RbConfig::CONFIG.merge('host_os' => host))
      expect(%w[macos linux windows].select { |system| kept.call({ os: system }) }).to eq([name])
      expect(kept.call({ os: %w[macos linux windows] })).to be(true)
    end
    expect([{ shell: 'zsh' }, { shell: 'bash' }, { shell: '/bin/zsh' }].map(&kept)).to eq([true, false, false])
    expect([{ ruby: '>= 3.0' }, { ruby: '< 3.0' }].map(&kept)).to eq([true, false])
    expect([{ env: { 'CI' => 'true' } }, { env: { CI: 'false' } }, { env: { OTHER: 'x' } }].map(&kept)).to eq([true, false, false])
    expect(kept.call({ shell: 'zsh', ruby: '< 3.0' })).to be(false)
  end

  it 'exposes its settings and base directory' do
    config = build(title: 'Demo', requires: 'ruby', redact: 'token')

    expect(config.to_h).to include(version: 2, mode: 'run', title: 'Demo', theme: 'macos', requires: ['ruby'], redact: ['token'])
    expect(config.base_dir).to eq(Dir.pwd)
    expect(described_class.new({ version: 2, steps: [] }, path: '/demo/session.yml').base_dir).to eq('/demo')
    expect(build.title).to eq('Terminal Session')
  end

  describe 'includes' do
    around { |example| Dir.mktmpdir { |dir| (@dir = File.realpath(dir)) && example.run } }

    def session_file(name, content)
      File.join(@dir, name).tap do |path|
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, content)
      end
    end

    it 'merges mappings, appends lists, and locates errors in every file' do
      session_file('base.yml', "version: 2\ntitle: Base\nrequires: [ruby]\nterminal:\n  rows: 10\n  columns: 40\nsteps:\n  - run: one\n")
      session_file('nested/more.yml', "version: 2\ninclude: ../base.yml\nterminal:\n  rows: 20\nsteps:\n  - run: two\n")
      path = session_file('session.yml', "version: 2\ninclude: [nested/more.yml]\ntitle: Main\nrequires: [git]\nsteps:\n  - run: three\n")

      config = described_class.parse(path)
      expect(config).to have_attributes(title: 'Main', requires: %w[ruby git])
      expect(config.terminal).to include(rows: 20, columns: 40)
      expect(config.steps).to eq([{ run: 'one' }, { run: 'two' }, { run: 'three' }])
      expect(config.source_paths.map { |file| File.basename(file) }).to contain_exactly('session.yml', 'more.yml', 'base.yml')

      { "terminal:\n  rows: 0\nsteps: []\n" => /session\.yml:4:3: terminal\.rows/,
        "steps:\n  - run: ok\n  - run: bad\n    cwd: 1\n" => /session\.yml:6:5: steps\[3\]\.cwd/ }.each do |content, message|
        session_file('session.yml', "version: 2\ninclude: nested/more.yml\n#{content}")
        expect { described_class.parse(path) }.to raise_error(Shellfie::ValidationError, message)
      end
      session_file('base.yml', "version: 2\nterminal:\n  rows: 0\n  columns: 0\nsteps: []\n")
      session_file('session.yml', "version: 2\ninclude: nested/more.yml\nsteps: []\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ValidationError, /base\.yml:4:3: terminal\.columns/)
    end

    it 'rejects circular, missing, and mistyped includes' do
      path = session_file('session.yml', "version: 2\ninclude: other.yml\nsteps: []\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /Included session file not found/)

      session_file('other.yml', "version: 2\ninclude: session.yml\nsteps: []\n")
      expect { described_class.parse(path) }
        .to raise_error(Shellfie::ParseError, 'Circular session include: session.yml -> other.yml -> session.yml')
      session_file('session.yml', "version: 2\ninclude: 1\nsteps: []\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /path must be a string/)
      ['', "# only a comment\n", "- a\n"].each do |content|
        session_file('session.yml', content)
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /Session must be a YAML mapping/)
      end
      expect { described_class.parse(File.join(@dir, 'missing.yml')) }.to raise_error(Shellfie::ParseError, /Session file not found/)
    end

    it 'applies a root policy declared by any including file' do
      session_file('outside.yml', "version: 2\nsteps: []\n")
      session_file('root/nested.yml', "version: 2\ninclude: ../outside.yml\nsteps: []\n")
      path = session_file('root/session.yml', "version: 2\ninclude: nested.yml\nsteps: []\n")
      expect { described_class.parse(path) }.not_to raise_error

      session_file('root/session.yml', "version: 2\ninclude: nested.yml\ninclude_policy: root\nsteps: []\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /escapes the session root/)
      session_file('root/nested.yml', "version: 2\ninclude: sub/inside.yml\ninclude_policy: allow\nsteps: []\n")
      session_file('root/sub/inside.yml', "version: 2\nsteps: []\n")
      expect { described_class.parse(path) }.not_to raise_error
    end

    it 'limits the number and total size of included files' do
      stub_const("#{described_class}::MAX_INCLUDE_FILES", 2)
      session_file('a.yml', "version: 2\nsteps: []\n")
      path = session_file('session.yml', '')
      session_file('session.yml', "version: 2\ninclude: [a.yml, a.yml]\nsteps: []\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /Too many session includes \(max 2\)/)
      session_file('session.yml', "version: 2\ninclude: a.yml\nsteps: []\n")
      expect { described_class.parse(path) }.not_to raise_error

      stub_const("#{described_class}::MAX_TOTAL_BYTES", Dir[File.join(@dir, '*.yml')].sum { |file| File.size(file) })
      expect { described_class.parse(path) }.not_to raise_error
      session_file('a.yml', "version: 2\nsteps: [ ]\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /too large in total/)
    end
  end

  it 'suggests corrections for misspelled session keys' do
    expect do
      described_class.new({ version: 2, termnal: {}, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /termnal -> terminal/)
  end

  it 'rejects included documents that are not mappings' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'invalid.yml'), "- not-a-mapping\n")
      path = File.join(dir, 'session.yml')
      File.write(path, "version: 2\ninclude: invalid.yml\nsteps: []\n")

      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /must be a YAML mapping/)
    end
  end

  it 'rejects NUL characters in the path of an include' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'session.yml')
      File.write(path, %(version: 2\ninclude: "a\\0b.yml"\nsteps: []\n))

      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /must not contain NUL characters/)
    end
  end

  it 'does not let a nested include relax its root policy' do
    Dir.mktmpdir do |dir|
      root = File.join(dir, 'root')
      Dir.mkdir(root)
      File.write(File.join(dir, 'outside.yml'), "version: 2\nsteps: []\n")
      File.write(File.join(root, 'nested.yml'),
                 "version: 2\ninclude: ../outside.yml\ninclude_policy: root\nsteps: []\n")
      path = File.join(root, 'session.yml')
      File.write(path, "version: 2\ninclude: nested.yml\nsteps: []\n")

      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /escapes the session root/)
    end
  end

  it 'rejects falsey include policies' do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, 'base.yml'), "version: 2\nsteps: []\n")
      path = File.join(dir, 'session.yml')
      File.write(path, "version: 2\ninclude: base.yml\ninclude_policy:\nsteps: []\n")

      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /include_policy/)
    end
  end

  it 'validates environment allowlists, key delays, and total timeouts' do
    config = described_class.new({
                                   version: 2,
                                   terminal: { env: { 'CI' => 'true' }, env_allowlist: ['CI'], total_timeout: '5s' },
                                   steps: [{ key: 'x', count: 2, delay: '10ms' }, { wait: { prompt: true } },
                                           { expect: { line: 'ok', elapsed_under: '5s' } }]
                                 })
    expect(config.terminal[:total_timeout]).to eq('5s')

    expect do
      described_class.new({ version: 2, terminal: { env: { 'TOKEN' => 'x' }, env_allowlist: ['CI'] }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /outside env_allowlist/)
    expect do
      described_class.new({ version: 2, steps: [{ wait: { prompt: false } }] })
    end.to raise_error(Shellfie::ValidationError, /prompt must be true/)
    expect do
      described_class.new({ version: 2, terminal: { env_allowlist: false }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /env_allowlist/)
    expect do
      described_class.new({ version: 2, terminal: { env_allowlist: %w[CI CI] }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /duplicates/)
    expect do
      described_class.new({ version: 2, terminal: { total_timeout: false }, steps: [] })
    end.to raise_error(Shellfie::ValidationError, /duration/)
    expect do
      described_class.new({ version: 2, steps: [{ key: 'x', delay: nil }] })
    end.to raise_error(Shellfie::ValidationError, /duration/)
    expect do
      described_class.new({ version: 2, steps: [{ key: 'x', count: 501, delay: '1ms' }] })
    end.to raise_error(Shellfie::ValidationError, /too many events/)

    expect do
      described_class.new({ version: 2, steps: Array.new(501) { { run: 'true', visibility: 'hidden' } } })
    end.not_to raise_error
  end

  it 'rejects cyclic aliases, non-symbolizable keys, and unbounded durations' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'session.yml')
      File.write(path, "version: 2\nsteps: &cycle\n  - wait: *cycle\n")
      expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /cycles/)
    end

    expect do
      described_class.new({ version: 2, steps: [], terminal: { 1 => 'bad' } })
    end.to raise_error(Shellfie::ValidationError, /keys/)
    expect do
      described_class.new({ version: 2, steps: [{ sleep: "#{'9' * 1_000}s" }] })
    end.to raise_error(Shellfie::ValidationError, /finite/)
  end

  it 'reports exact source locations' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'session.yml')
      File.write(path, "version: 2\nterminal:\n  columns: nope\nsteps: []\n")

      expect { described_class.parse(path) }
        .to raise_error(Shellfie::ValidationError, /session\.yml:3:3: terminal\.columns/)
    end
  end

  it 'reports the included source location after array merging' do
    Dir.mktmpdir do |dir|
      included = File.join(dir, 'included.yml')
      root = File.join(dir, 'session.yml')
      File.write(included, "version: 2\nsteps:\n  - type: echo bad\n    speed: nope\n")
      File.write(root, "version: 2\ninclude: included.yml\nsteps:\n  - run: echo good\n")

      expect { described_class.parse(root) }
        .to raise_error(Shellfie::ValidationError, /included\.yml:4:5: steps\[0\]\.speed/)
    end
  end
end
