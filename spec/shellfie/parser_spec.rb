# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

RSpec.describe Shellfie::Parser do
  describe '.parse_string' do
    it 'parses simple config' do
      yaml = <<~YAML
        theme: macos
        title: "Test Terminal"
        lines:
          - prompt: "$ "
            command: "echo hello"
      YAML

      config = described_class.parse_string(yaml)

      expect(config.theme).to eq('macos')
      expect(config.title).to eq('Test Terminal')
      expect(config.lines.size).to eq(1)
      expect(config.lines.first.prompt).to eq('$ ')
      expect(config.lines.first.command).to eq('echo hello')
    end

    it 'applies default values' do
      yaml = <<~YAML
        title: "Test"
        lines:
          - prompt: "$ "
            command: "test"
      YAML

      config = described_class.parse_string(yaml)

      expect(config.theme).to eq('macos')
      expect(config.window[:width]).to eq(600)
      expect(config.window[:padding]).to eq(20)
    end

    it 'parses output lines' do
      yaml = <<~YAML
        title: "Test"
        lines:
          - output: |
              Line 1
              Line 2
      YAML

      config = described_class.parse_string(yaml)

      expect(config.lines.first.output).to include('Line 1')
      expect(config.lines.first.output).to include('Line 2')
    end

    it 'parses animation frames' do
      yaml = <<~YAML
        title: "Test"
        animation:
          typing_speed: 100
          loop: true
        frames:
          - prompt: "$ "
            type: "echo test"
            delay: 500
      YAML

      config = described_class.parse_string(yaml)

      expect(config.animated?).to be true
      expect(config.frames.size).to eq(1)
      expect(config.frames.first.type).to eq('echo test')
      expect(config.frames.first.delay).to eq(500)
    end

    it 'parses semantic line colors and selection' do
      yaml = <<~YAML
        lines:
          - prompt: "$ "
            command: "echo test"
            prompt_color: green
            command_color: "#ff00ff"
            selected: true
      YAML

      config = described_class.parse_string(yaml)

      expect(config.lines.first.prompt_color).to eq('green')
      expect(config.lines.first.command_color).to eq('#ff00ff')
      expect(config.lines.first.selected).to be true
    end

    it 'allows YAML aliases' do
      yaml = <<~YAML
        lines:
          - &base
            prompt: "$ "
            command: "echo aliased"
          - *base
      YAML

      expect(described_class.parse_string(yaml).lines.last.command).to eq('echo aliased')
    end

    it 'parses config version and color overrides' do
      yaml = <<~YAML
        version: 1
        theme: custom
        window_theme: windows
        color_scheme: dracula
        colors:
          background: "#111111"
        window_decoration:
          corner_radius: 4
        limits:
          max_lines: 100
        lines:
          - output: "test"
      YAML

      config = described_class.parse_string(yaml)

      expect(config.theme).to eq('custom')
      expect(config.window_theme).to eq('windows')
      expect(config.color_scheme).to eq('dracula')
      expect(config.colors[:background]).to eq('#111111')
      expect(config.window_decoration[:corner_radius]).to eq(4)
    end
  end

  describe '.parse' do
    it 'raises ParseError for non-existent file' do
      expect { described_class.parse('/nonexistent/path.yml') }.to raise_error(Shellfie::ParseError, /not found/)
    end

    it 'loads included YAML relative to the config file' do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'base.yml'), "title: Included\n")
        config_path = File.join(dir, 'terminal.yml')
        File.write(config_path, <<~YAML)
          include: base.yml
          lines:
            - output: "test"
        YAML

        expect(described_class.parse(config_path).title).to eq('Included')
      end
    end

    it 'reports circular includes with the include chain' do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'a.yml'), "include: b.yml\nlines:\n  - output: a\n")
        File.write(File.join(dir, 'b.yml'), "include: a.yml\n")

        expect { described_class.parse(File.join(dir, 'a.yml')) }
          .to raise_error(Shellfie::ParseError, /a\.yml -> b\.yml -> a\.yml/)
      end
    end

    it 'rejects non-string include paths' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'a.yml')
        File.write(path, "include: 123\nlines:\n  - output: a\n")

        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /path must be a string/)
      end
    end

    it 'reports source locations and typo suggestions' do
      Dir.mktmpdir do |dir|
        path = File.join(dir, 'bad.yml')
        File.write(path, "theem: macos\nlines:\n  - output: ok\n")

        expect { described_class.parse(path) }
          .to raise_error(Shellfie::ValidationError, /bad\.yml:1:.*theem -> theme/)
      end
    end

    it 'reports nested source lines and included source files' do
      Dir.mktmpdir do |dir|
        included = File.join(dir, 'included.yml')
        File.write(included, "window:\n  width: 1\n")
        path = File.join(dir, 'root.yml')
        File.write(path, "include: included.yml\nlines:\n  - output: ok\n")

        expect { described_class.parse(path) }
          .to raise_error(Shellfie::ValidationError, /included\.yml:2:3: window\.width/)
      end
    end

    it 'rejects NUL characters in the path of an include' do
      expect { described_class.parse_string(%(include: "a\\0b.yml"\nlines:\n  - output: ok\n), base_dir: Dir.pwd) }
        .to raise_error(Shellfie::ParseError, /must not contain NUL characters/)
    end

    it 'can restrict includes to the root configuration directory' do
      Dir.mktmpdir do |dir|
        root = File.join(dir, 'root')
        Dir.mkdir(root)
        File.write(File.join(dir, 'outside.yml'), "title: Outside\n")
        path = File.join(root, 'config.yml')
        File.write(path, "include: ../outside.yml\ninclude_policy: root\nlines:\n  - output: ok\n")

        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /escapes the configuration root/)
      end
    end

    describe 'with included files' do
      around { |example| Dir.mktmpdir { |dir| (@dir = File.realpath(dir)) && example.run } }

      def config_file(name, content)
        File.join(@dir, name).tap do |path|
          FileUtils.mkdir_p(File.dirname(path))
          File.write(path, content)
        end
      end

      it 'reports empty files as empty configurations' do
        ['', "# only a comment\n"].each do |content|
          path = config_file('config.yml', content)
          expect { described_class.parse(path) }
            .to raise_error(Shellfie::ValidationError, "#{path}: Empty configuration")
        end
      end

      it 'reads standard input relative to the working directory' do
        config_file('base.yml', "title: Base\n")
        input = $stdin
        Dir.chdir(@dir) do
          $stdin = StringIO.new("include: base.yml\nlines:\n  - output: 日本語\n")
          expect(described_class.parse('-')).to have_attributes(title: 'Base', lines: [have_attributes(output: '日本語')])
          $stdin = StringIO.new('')
          expect { described_class.parse('-') }.to raise_error(Shellfie::ValidationError, 'Empty configuration')
          $stdin = StringIO.new('x' * (described_class::MAX_INCLUDE_BYTES + 1))
          expect { described_class.parse('-') }.to raise_error(Shellfie::ParseError, /too large/)
        end
      ensure
        $stdin = input
      end

      it 'accepts empty includes and rejects ones that are not mappings' do
        path = config_file('config.yml', "include: [base.yml]\nlines:\n  - output: x\n")
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /file not found: base\.yml/)
        config_file('base.yml', '')
        expect(described_class.parse(path).lines.size).to eq(1)
        ["- a\n", "text\n"].each do |content|
          config_file('base.yml', content)
          expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /must be a YAML mapping: .*base\.yml/)
        end
      end

      it 'merges nested includes and records every source' do
        config_file('base.yml', "title: Base\nwindow:\n  width: 700\n  padding: 5\n")
        config_file('sub/more.yml', "include: ../base.yml\nwindow:\n  padding: 6\n")
        path = config_file('config.yml', "include: [base.yml, sub/more.yml]\nlines:\n  - output: x\n")

        config = described_class.parse(path)
        expect(config).to have_attributes(title: 'Base', headless: false)
        expect(config.window).to include(width: 700, padding: 6)
        expect(config.source_paths.map { |file| File.basename(file) }).to contain_exactly('config.yml', 'base.yml', 'more.yml')
      end

      it 'keeps a root policy in nested includes and applies the ones they declare' do
        config_file('outside.yml', "title: Outside\n")
        config_file('root/nested.yml', "include: ../outside.yml\n")
        path = config_file('root/config.yml', "include: nested.yml\nlines:\n  - output: x\n")
        expect(described_class.parse(path).title).to eq('Outside')

        config_file('root/nested.yml', "include: ../outside.yml\ninclude_policy: root\n")
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /escapes the configuration root/)
        config_file('root/nested.yml', "include: ../outside.yml\ninclude_policy: allow\n")
        config_file('root/config.yml', "include: nested.yml\ninclude_policy: root\nlines:\n  - output: x\n")
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /escapes the configuration root/)
        config_file('root/nested.yml', "include: inside.yml\ninclude_policy: none\n")
        config_file('root/inside.yml', "title: Inside\n")
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /include_policy must be allow or root/)
        config_file('root/nested.yml', "include: inside.yml\n")
        expect(described_class.parse(path).title).to eq('Inside')
      end

      it 'limits the size of each file, their total, and their depth' do
        path = config_file('config.yml', "include: base.yml\nlines:\n  - output: x\n")
        base = config_file('base.yml', '#' * described_class::MAX_INCLUDE_BYTES)
        expect(described_class.parse(path).lines.size).to eq(1)
        config_file('base.yml', '#' * (described_class::MAX_INCLUDE_BYTES + 1))
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /file is too large: .*base\.yml/)

        config_file('base.yml', "title: Base\n")
        stub_const("#{described_class}::MAX_TOTAL_INCLUDE_BYTES", File.size(path) + File.size(base))
        expect(described_class.parse(path).title).to eq('Base')
        config_file('base.yml', "title: Longer\n")
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /too large in total/)

        stub_const("#{described_class}::MAX_TOTAL_INCLUDE_BYTES", 1_000)
        config_file('deep.yml', "title: Deep\n")
        config_file('base.yml', "include: deep.yml\n")
        stub_const("#{described_class}::MAX_INCLUDE_DEPTH", 2)
        expect(described_class.parse(path).title).to eq('Deep')
        stub_const("#{described_class}::MAX_INCLUDE_DEPTH", 1)
        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /include depth exceeds 1/)
      end

      it 'points at the setting that is wrong' do
        {
          "title: ok\nlines:\n  - output: ok\n  - output: ok\n    selected: 1\n" => '5:5',
          "lines:\n  - output: ok\nwindow_decoration:\n  shadow:\n    blur: 1\n    colour: red\n" => '6:5',
          "lines:\n  - output: ok\nwindow_theme: nope\n" => '3:1', "theme: nope\nlines:\n  - output: ok\n" => '1:1',
          "lines:\n  - output: ok\nheadless: 1\n" => '3:1', "lines:\n  - output: ok\ntitle: 1\n" => '3:1',
          "lines:\n  - output: ok\n? [a, b]\n: 1\nfont:\n  size: 0\n" => nil
        }.each do |content, position|
          path = config_file('config.yml', content)
          expect { described_class.parse(path) }
            .to raise_error(Shellfie::ValidationError, position ? /config\.yml:#{position}: / : /config\.yml/), content
        end
      end
    end

    it 'bounds the total number of include references' do
      Dir.mktmpdir do |dir|
        File.write(File.join(dir, 'shared.yml'), "lines:\n  - output: shared\n")
        path = File.join(dir, 'root.yml')
        File.write(path, "include:\n#{"  - shared.yml\n" * (described_class::MAX_INCLUDE_FILES + 1)}")

        expect { described_class.parse(path) }.to raise_error(Shellfie::ParseError, /Too many YAML includes/)
        File.write(path, "include:\n#{"  - shared.yml\n" * (described_class::MAX_INCLUDE_FILES - 1)}")
        expect(described_class.parse(path).lines.size).to eq(1)
      end
    end
  end
end
