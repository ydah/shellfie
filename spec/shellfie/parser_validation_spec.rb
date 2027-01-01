# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Shellfie::Parser do
  describe '.parse_string validation' do
    it 'rejects oversized direct input before parsing' do
      oversized = 'x' * (described_class::MAX_INCLUDE_BYTES + 1)

      expect { described_class.parse_string(oversized) }.to raise_error(Shellfie::ParseError, /too large/)
    end

    it 'never leaks parser implementation errors for arbitrary bytes' do
      random = Random.new(12_345)

      100.times do
        described_class.parse_string(random.bytes(random.rand(0..128)))
      rescue Shellfie::Error
        nil
      end
    end

    it 'rejects cyclic YAML aliases before config normalization' do
      yaml = "colors:\n  background: &cycle [*cycle]\nlines:\n  - output: ok\n"

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ParseError, /must not contain cycles/)
    end

    it 'raises ParseError for invalid YAML' do
      expect { described_class.parse_string('{ invalid: yaml: content }') }.to raise_error(Shellfie::ParseError)
    end

    it 'wraps invalid YAML aliases as ParseError' do
      expect do
        described_class.parse_string("lines: *missing\n")
      end.to raise_error(Shellfie::ParseError, /unknown (?:alias|anchor)/i)
    end

    it 'raises ValidationError for empty config' do
      expect { described_class.parse_string('') }.to raise_error(Shellfie::ValidationError)
    end

    it 'rejects invalid settings with the name of the setting' do
      long_delay = Shellfie::Parser::ValidatesInput::MAX_FRAME_DELAY_MS + 1
      {
        '{}' => /Empty configuration/, 'title: x' => /either 'lines' or 'frames'/, "lines:\nframes:" => /either/,
        'include_policy: none' => /include_policy/, 'window: x' => /window must be a mapping/,
        'font: { sise: 1 }' => /Unknown font key.*sise -> size/, 'animation: { sped: 1 }' => /Unknown animation key/,
        'cursor: { stile: x }' => /Unknown cursor key/, 'limits: { max_line: 1 }' => /Unknown limits key/,
        'window_decoration: { shadow: { blurr: 1 } }' => /Unknown window_decoration.shadow key/,
        'window_theme: x' => /Invalid window_theme 'x'\n.*: .*macos/, 'dark_color_scheme: x' => /Invalid dark_color_scheme 'x'/, 'color_scheme: x' => /Invalid color_scheme 'x'\n.*: .*dracula/,
        'lines: [x]' => /lines\[0\] must be a mapping/, 'lines: [{ prompt_color: red }]' => /at least one of prompt/,
        'lines: [{ output: x, selected: 1 }]' => /lines\[0\].selected must be true or false/,
        'frames: x' => /frames must be an array/, 'frames: [x]' => /frames\[0\] must be a mapping/,
        'frames: [{ typo: x }]' => /Unknown frames\[0\] key/, 'frames: [{ output_color: red }]' => /must include type/,
        'frames: [{ type: x, prompt: 1 }]' => /frames\[0\].prompt must/, 'frames: [{ output: 1 }]' => /frames\[0\].output must/,
        'frames: [{ screen: x }]' => /array of strings/, 'frames: [{ screen: [1] }]' => /array of strings/,
        'frames: [{ type: x, prompt_color: 1 }]' => /prompt_color must/,
        'frames: [{ type: x, command_color: 1 }]' => /command_color must/,
        'frames: [{ type: x, output_color: 1 }]' => /output_color must/,
        'frames: [{ delay: x }]' => /delay must be a non-negative integer/,
        "frames: [{ delay: #{long_delay} }]" => /delay must be at most/
      }.each do |yaml, message|
        expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, message), yaml
      end
      expect(described_class.parse_string("frames: [{ delay: 0 }, { delay: #{long_delay - 1} }]").frames.size).to eq(2)
    end

    it 'rejects parts of YAML files that would be ignored or are not text' do
      {
        "---\nlines: []\n---\nlines: []\n" => 'Only one YAML document is allowed in a file at line 3 column 1',
        "title: a\nlines:\n  - output: b\n    output: c\n" => 'Repeated key: output at line 4 column 5',
        "title: 2026-1\nlines:\n  - output: 2026-12-31\n" => 'Put quotes around 2026-12-31 to use it as text at line 3 column 13',
        "title: 2026-12-31 10:00:00\n" => 'Put quotes around 2026-12-31 10:00:00 to use it as text at line 1 column 8',
        "title: :a\n" => 'Put quotes around :a to use it as text at line 1 column 8'
      }.each do |yaml, message|
        expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ParseError, message), yaml
      end
      merged = "---\nlines:\n  - &first { output: a }\n  - &second { prompt: b }\n  - <<: *first\n    <<: *second\n---\n"
      expect(described_class.parse_string(merged).lines.size).to eq(3)
    end

    it 'limits nesting and the number of collections' do
      nested = ->(depth) { "#{'[' * depth}#{']' * depth}" }
      expect(Shellfie::YAMLSafety.validate_tree(YAML.safe_load(nested.call(101)))).to be_an(Array)
      expect { described_class.parse_string(nested.call(102)) }.to raise_error(Shellfie::ParseError, /nesting is too deep/)

      stub_const('Shellfie::YAMLSafety::MAX_NODES', 3)
      expect(Shellfie::YAMLSafety.validate_tree({ a: [], b: {} })).to eq({ a: [], b: {} })
      expect { Shellfie::YAMLSafety.validate_tree([[], [], []]) }.to raise_error(Shellfie::ParseError, /max 3 collections/)
    end

    it 'raises ValidationError for invalid theme' do
      yaml = <<~YAML
        theme: nonexistent
        lines:
          - prompt: "$ "
            command: "test"
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /Invalid theme/)
    end

    it 'raises ValidationError for non-mapping YAML' do
      expect { described_class.parse_string("- lines\n") }.to raise_error(Shellfie::ValidationError, /YAML mapping/)
    end

    it 'raises ValidationError for unknown top-level keys' do
      yaml = <<~YAML
        commnad: typo
        lines:
          - prompt: "$ "
            command: "test"
      YAML

      expect do
        described_class.parse_string(yaml)
      end.to raise_error(Shellfie::ValidationError, /Unknown configuration key/)
    end

    it 'raises ValidationError for invalid line keys' do
      yaml = <<~YAML
        lines:
          - commnad: "test"
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /Unknown lines\[0\] key/)
    end

    it 'raises ValidationError for invalid line value types' do
      yaml = <<~YAML
        lines:
          - output: 123
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /lines\[0\].output/)
    end

    it 'raises ValidationError when lines is not an array' do
      yaml = <<~YAML
        lines:
          prompt: "$ "
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /lines must be an array/)
    end

    it 'raises ValidationError for invalid frame shape' do
      yaml = <<~YAML
        frames:
          - prompt: "$ "
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /prompt requires type/)
    end

    it 'raises ValidationError for invalid frame value types' do
      yaml = <<~YAML
        frames:
          - type: ["echo"]
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /frames\[0\].type/)
    end

    it 'raises ValidationError for unknown nested keys' do
      yaml = <<~YAML
        window:
          widht: 600
        lines:
          - output: "test"
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /Unknown window key/)
    end

    it 'raises ValidationError for unknown color and decoration keys' do
      expect do
        described_class.parse_string("colors:\n  foregorund: '#fff'\nlines:\n  - output: test\n")
      end.to raise_error(Shellfie::ValidationError, /Unknown colors key/)

      expect do
        described_class.parse_string("window_decoration:\n  raduis: 2\nlines:\n  - output: test\n")
      end.to raise_error(Shellfie::ValidationError, /Unknown window_decoration key/)
    end

    it 'raises ValidationError for window boundary values' do
      yaml = <<~YAML
        window:
          width: 120
          padding: 40
          visible_lines: 0
        lines:
          - output: "test"
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /window.visible_lines/)
    end

    it 'raises ValidationError for scroll offset bounds' do
      yaml = <<~YAML
        window:
          scroll_offset: -0.01
        lines:
          - output: "test"
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /window.scroll_offset/)
    end

    it 'raises ValidationError for animation boundary values' do
      yaml = <<~YAML
        animation:
          max_frames: 0
        frames:
          - output: "test"
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /animation.max_frames/)
    end

    it 'raises ValidationError for invalid frame delay bounds' do
      yaml = <<~YAML
        frames:
          - delay: -1
      YAML

      expect { described_class.parse_string(yaml) }.to raise_error(Shellfie::ValidationError, /frames\[0\].delay/)
    end
  end
end
