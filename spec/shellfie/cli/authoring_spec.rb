# frozen_string_literal: true

require 'json'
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
    expect { described_class.new(%w[completion bash]).run }.to output(/complete.*shellfie/).to_stdout
    expect { described_class.new(%w[completion powershell]).run }.to output(/Register-ArgumentCompleter/).to_stdout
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

  it 'runs version 2 sessions when an included file changes' do
    Dir.mktmpdir do |dir|
      included = File.join(dir, 'steps.yml')
      input = File.join(dir, 'session.yml')
      File.write(included, "version: 2\nsteps: []\n")
      File.write(input, "version: 2\ninclude: steps.yml\nsteps: []\n")
      cli = described_class.new(['watch', input, '-o', File.join(dir, 'out.svg'), '--interval', '0.01'])
      expect(cli).to receive(:run_session).with(have_attributes(output: File.join(dir, 'out.svg'), force: true))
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
