# frozen_string_literal: true

require 'json'
require 'open3'
require 'spec_helper'
require 'tmpdir'
require 'stringio'

RSpec.describe Shellfie::CLI do
  it 'creates, formats, and compiles a config' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'terminal.yml')
      expect { described_class.new(['new', path]).run }.to output(/Created/).to_stdout
      expect { described_class.new(['format', path]).run }.to output(/Formatted|Unchanged/).to_stdout

      output = capture_stdout { described_class.new(['compile', path, '--format', 'json']).run }
      expect(JSON.parse(output)).to include('version' => 1, 'theme' => 'macos')
    end
  end

  it 'prints schemas and shell completions' do
    expect { described_class.new(%w[schema 2]).run }.to output(/Shellfie executable session/).to_stdout
  end

  describe 'shell completion' do
    # The words before the cursor, followed by the expected candidates.
    completions = {
      %w[shellfie re] => %w[record replay],
      %w[shellfie generate --co] => %w[--command --color-scheme],
      %w[shellfie generate a.yml -s] => %w[-s],
      ['shellfie', 'generate', 'a.yml', '-s', ''] => %w[1 2 3],
      %w[shellfie validate --format j] => %w[json junit],
      %w[shellfie run --format js] => %w[json],
      ['shellfie', 'completion', ''] => %w[bash zsh fish powershell],
      %w[shellfie generate conf] => []
    }

    def completion(shell)
      capture_stdout { described_class.new(['completion', shell]).run }
    end

    def run_shell(*command, script)
      Open3.capture2e(*command, stdin_data: script)
    rescue Errno::ENOENT
      skip "#{command.first} is not installed"
    end

    it 'completes commands, options, and values in bash' do
      skip 'bash on Windows runs in WSL' if Gem.win_platform?

      calls = completions.keys.map do |words|
        "COMP_WORDS=(#{words.map { |word| "'#{word}'" }.join(' ')}); COMP_CWORD=#{words.size - 1}; _shellfie; echo \"${COMPREPLY[*]}\""
      end
      output, = run_shell('bash', [completion('bash'), *calls].join("\n"))
      expect(output.lines(chomp: true).map(&:split)).to eq(completions.values)
    end

    it 'completes commands, options, and values in PowerShell' do
      calls = completions.keys.map do |words|
        line = words.join(' ')
        "'result:' + (([Management.Automation.CommandCompletion]::CompleteInput('#{line}', #{line.size}, $null)." \
          "CompletionMatches | Where-Object ResultType -ne 'ProviderItem' | ForEach-Object CompletionText) -join ' ')"
      end
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'completion.ps1')
        File.write(path, [completion('powershell'), *calls].join("\n"))
        output, = run_shell('pwsh', '-NoProfile', '-NonInteractive', '-File', path, '')
        results = output.gsub(/\e\[[?\d;]*[a-zA-Z]/, '').scan(/^result:(.*)$/).map { |(line)| line.split }
        expect(results).to eq(completions.values), output.inspect
      end
    end

    it 'prints valid zsh and fish scripts' do
      { 'zsh' => /_describe/, 'fish' => /-l scale -s s -x -a '1 2 3'/ }.each do |shell, content|
        script = completion(shell)
        expect(script).to match(content)
        output, status = Open3.capture2e(shell, '-n', stdin_data: script)
        expect(output).to eq('')
        expect(status).to be_success
      rescue Errno::ENOENT
        next
      end
    end

    it 'rejects unknown shells' do
      expect { Shellfie::CLI::Completion.script('tcsh') }.to raise_error(Shellfie::ValidationError, /bash, zsh, fish/)
    end
  end

  it 'creates every documented template' do
    Dir.mktmpdir do |dir|
      %w[static animation run tui ci theme-gallery].each do |template|
        path = File.join(dir, "#{template}.yml")
        expect { described_class.new(['new', path, '--template', template]).run }.to output(/Created/).to_stdout
        expect(File.read(path)).to include('version:')
      end
    end
  end

  it 'refuses to drop comments unless forced' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'terminal.yml')
      content = %(version: 1\nlines:\n  - output: "日本 # text"\n  - output: |\n      # text\n  - output: ok # note\n)
      File.write(path, content, encoding: 'UTF-8')

      expect { described_class.new(['format', path]).run }
        .to output(/comment on line 6/).to_stderr.and raise_error(SystemExit)
      expect(File.read(path, encoding: 'UTF-8')).to eq(content)
      expect { described_class.new(['format', path, '--force']).run }.to output(/Formatted/).to_stdout
      expect(File.read(path, encoding: 'UTF-8')).not_to include('note')
      expect { described_class.new(['format', path, '--check']).run }.to output(/Formatted/).to_stdout
    end
  end

  it 'formats every file and reports the ones that it cannot format' do
    Dir.mktmpdir do |dir|
      paths = %w[a.yml b.yml c.yml].map { |name| File.join(dir, name) }
      paths.zip(["title:   a\n", "title: b # comment\n", "title:   c\n"]) { |path, content| File.write(path, content) }

      expect { expect { described_class.new(['format', *paths]).run }.to raise_error(SystemExit) { |error| expect(error.status).to eq(2) } }
        .to output(/Formatted: .*a\.yml\nFormatted: .*c\.yml/).to_stdout.and output(/comment on line 1 of .*b\.yml/).to_stderr
      expect(paths.map { |path| File.read(path) }).to eq(["---\ntitle: a\n", "title: b # comment\n", "---\ntitle: c\n"])
    end
  end

  it 'accepts its own formatting of non-ASCII text' do
    Dir.mktmpdir do |dir|
      path = File.join(dir, 'terminal.yml')
      File.write(path, %(lines: [{output: "日本語"}]\n), encoding: 'UTF-8')

      expect { described_class.new(['format', path]).run }.to output(/Formatted/).to_stdout
      expect(File.binread(path)).not_to include("\r")
      expect { described_class.new(['format', path, '--check']).run }.to output(/Formatted/).to_stdout
    end
  end

  it 'watches included configuration files' do
    Dir.mktmpdir do |dir|
      included = File.join(dir, 'included.yml')
      input = File.join(dir, 'root.yml')
      File.write(included, "title: First\n")
      File.write(input, "include: included.yml\nlines:\n  - output: ok\n")
      output = File.join(dir, 'out.svg')
      cli = described_class.new(['watch', input, '-o', output, '--interval', '0.01', '--color-scheme', 'nord', '--quiet'])
      rendered = []
      allow(cli).to receive(:sleep) do
        rendered << File.read(output)
        raise Interrupt if rendered.size == 2

        File.write(included, "title: Second\n")
        File.utime(Time.now, Time.now + 5, included)
      end

      expect { cli.run }.to output(/Stopped/).to_stdout
      expect(rendered).to match([include('First', '#2e3440'), include('Second', '#2e3440')])
    end
  end

  it 'watches terminal output' do
    Dir.mktmpdir do |dir|
      input = File.join(dir, 'build.log')
      output = File.join(dir, 'out.svg')
      File.write(input, "first: [\n")
      cli = described_class.new(['watch', input, '--text', '-o', output, '--quiet'])
      rendered = []
      allow(cli).to receive(:sleep) do
        rendered << File.read(output)
        raise Interrupt if rendered.size == 2

        File.write(input, "second: [\n")
        File.utime(Time.now, Time.now + 5, input)
      end

      expect { cli.run }.to output(/Stopped/).to_stdout
      expect(rendered).to match([include('first: ['), include('second: [')])
    end
  end

  it 'renders again when a file changes while it is rendering' do
    Dir.mktmpdir do |dir|
      input = File.join(dir, 'root.yml')
      output = File.join(dir, 'out.svg')
      File.write(input, "lines:\n  - output: first\n")
      cli = described_class.new(['watch', input, '-o', output, '--quiet'])
      allow(Shellfie::Renderer).to receive(:new).and_wrap_original do |original, *args|
        original.call(*args).tap do
          File.write(input, "lines:\n  - output: second\n")
          File.utime(Time.now, Time.now + 5, input)
        end
      end
      checks = 0
      allow(cli).to receive(:sleep) { raise Interrupt if (checks += 1) == 2 }

      expect { cli.run }.to output(/Stopped/).to_stdout
      expect(File.read(output)).to include('second')
    end
  end

  it 'does not watch a missing file' do
    expect { expect { described_class.new(%w[watch missing.yml -o out.svg]).run }.to raise_error(SystemExit) { |error| expect(error.status).to eq(2) } }
      .to output("Error: Input file not found: missing.yml\n").to_stderr
  end

  it 'keeps watching after an error' do
    Dir.mktmpdir do |dir|
      input = File.join(dir, 'root.yml')
      output = File.join(dir, 'out.svg')
      File.write(input, "lines: 1\n")
      cli = described_class.new(['watch', input, '-o', output, '--quiet'])
      checks = 0
      allow(cli).to receive(:sleep) do
        raise Interrupt if (checks += 1) == 2

        File.write(input, "lines:\n  - output: fixed\n")
        File.utime(Time.now, Time.now + 5, input)
      end

      expect { cli.run }.to output(/Stopped/).to_stdout.and output(/Error: .*lines/).to_stderr
      expect(File.read(output)).to include('fixed')
    end
  end

  it 'runs version 2 sessions when an included file changes' do
    Dir.mktmpdir do |dir|
      included = File.join(dir, 'steps.yml')
      input = File.join(dir, 'session.yml')
      File.write(included, "version: 2\nsteps: []\n")
      File.write(input, "version: 2\ninclude: steps.yml\nsteps: []\n")
      cli = described_class.new(['watch', input, '-o', File.join(dir, 'out.svg'), '--interval', '0.01'])
      expect(cli).to receive(:run_session).with(have_attributes(output: [File.join(dir, 'out.svg')], force: true))
      allow(cli).to receive(:sleep) { raise Interrupt }

      expect { cli.run }.to output(/Stopped/).to_stdout
    end
  end

  def capture_stdout
    original = $stdout
    output = StringIO.new
    $stdout = output
    yield
    output.string
  ensure
    $stdout = original
  end
end
