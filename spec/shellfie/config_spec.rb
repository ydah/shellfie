# frozen_string_literal: true

require 'spec_helper'

RSpec.describe Shellfie::Config do
  describe '#initialize' do
    it 'sets default values' do
      config = described_class.new

      expect(config.theme).to eq('macos')
      expect(config.window[:width]).to eq(600)
      expect(config.window[:padding]).to eq(20)
      expect(config.font[:family]).to eq('Monaco')
      expect(config.font[:size]).to eq(14)
    end

    it 'merges provided options with defaults' do
      config = described_class.new(
        theme: 'ubuntu',
        window: { width: 800 }
      )

      expect(config.theme).to eq('ubuntu')
      expect(config.window[:width]).to eq(800)
      expect(config.window[:padding]).to eq(20)
    end

    it 'deep-freezes defaults and instance state' do
      config = described_class.new

      expect(config.window).to be_frozen
      expect { config.window[:width] = 700 }.to raise_error(FrozenError)
      expect(described_class.new.window[:width]).to eq(600)
      config = described_class.new(theme: +'macos', window_theme: +'macos', color_scheme: +'nord', title: +'Demo', source_paths: [+'a.yml'],
                                   font: { family: +'Mono' }, lines: [Shellfie::Line.new(output: 'x')])
      %i[theme window_theme color_scheme colors window_decoration title window font lines animation frames cursor limits source_paths]
        .each { |name| expect(config.public_send(name)).to be_frozen, name.to_s }
      expect([config.font[:family], config.source_paths.first, config.lines.first]).to all(be_frozen)
    end

    it 'validates themes' do
      expect { described_class.new(theme: 'missing') }.to raise_error(Shellfie::ValidationError, /Invalid theme/)
    end

    it 'validates window dimensions' do
      expect { described_class.new(window: { width: 0 }) }.to raise_error(Shellfie::ValidationError, /window.width/)
      expect do
        described_class.new(window: { padding: -1 })
      end.to raise_error(Shellfie::ValidationError, /window.padding/)
      expect do
        described_class.new(window: { width: 200, padding: 41 })
      end.to raise_error(Shellfie::ValidationError, /padding/)
      expect(described_class.new(window: { height: 630 }).window[:height]).to eq(630)
      expect { described_class.new(window: { height: 0 }) }.to raise_error(Shellfie::ValidationError, /window.height/)
    end

    it 'validates East Asian ambiguous width' do
      expect(described_class.new(window: { ambiguous_width: 2 }).window[:ambiguous_width]).to eq(2)
      expect { described_class.new(window: { ambiguous_width: 3 }) }
        .to raise_error(Shellfie::ValidationError, /ambiguous_width/)
    end

    it 'validates OSC handling policy' do
      expect(described_class.new(window: { osc_policy: 'preserve' }).window[:osc_policy]).to eq('preserve')
      expect { described_class.new(window: { osc_policy: 'execute' }) }
        .to raise_error(Shellfie::ValidationError, /osc_policy/)
      expect(described_class.new(window: { graphics_policy: 'error' }).window[:graphics_policy]).to eq('error')
      expect { described_class.new(window: { graphics_policy: 'render' }) }
        .to raise_error(Shellfie::ValidationError, /graphics_policy/)
    end

    it 'validates animation playback order' do
      expect(described_class.new(animation: { direction: 'ping_pong', loop_offset: 2 }).animation)
        .to include(direction: 'ping_pong', loop_offset: 2)
      expect { described_class.new(animation: { direction: 'sideways' }) }
        .to raise_error(Shellfie::ValidationError, /animation.direction/)
      expect { described_class.new(animation: { loop_offset: -1 }) }
        .to raise_error(Shellfie::ValidationError, /animation.loop_offset/)
    end

    it 'divides delays by whole playback speeds without rounding' do
      expect(80 / described_class.new(animation: { playback_speed: 100 }).animation[:playback_speed]).to eq(0.8)
    end

    it 'validates opacity and overflow mode' do
      expect do
        described_class.new(window: { opacity: 1.5 })
      end.to raise_error(Shellfie::ValidationError, /window.opacity/)
      expect do
        described_class.new(window: { scroll_offset: 1.1 })
      end.to raise_error(Shellfie::ValidationError, /scroll_offset/)
      expect do
        described_class.new(window: { overflow: 'spill' })
      end.to raise_error(Shellfie::ValidationError, /window.overflow/)
    end

    it 'validates boolean settings' do
      expect { described_class.new(window: { wrap: 'yes' }) }.to raise_error(Shellfie::ValidationError, /window.wrap/)
      expect do
        described_class.new(animation: { loop: 'yes' })
      end.to raise_error(Shellfie::ValidationError, /animation.loop/)
      expect { described_class.new(headless: 'yes') }.to raise_error(Shellfie::ValidationError, /headless/)
    end

    it 'validates font names and gradients' do
      expect { described_class.new(font: { family: 123 }) }.to raise_error(Shellfie::ValidationError, /font.family/)
      expect do
        described_class.new(window: { background_gradient: ['#000000'] })
      end.to raise_error(Shellfie::ValidationError, /background_gradient/)
    end

    it 'validates custom decoration and color value types' do
      expect do
        described_class.new(window_decoration: { title_bar_height: 'nope' })
      end.to raise_error(Shellfie::ValidationError, /title_bar_height/)
      expect { described_class.new(colors: { foreground: 1 }) }.to raise_error(Shellfie::ValidationError, /colors/)
    end

    it 'validates animation settings' do
      expect do
        described_class.new(animation: { typing_chunk_size: 0 })
      end.to raise_error(Shellfie::ValidationError,
                         /typing_chunk_size/)
      expect do
        described_class.new(animation: { typing_jitter: 2.0 })
      end.to raise_error(Shellfie::ValidationError, /typing_jitter/)
      expect do
        described_class.new(animation: { palette: 'bad' })
      end.to raise_error(Shellfie::ValidationError, /animation.palette/)
      expect do
        described_class.new(animation: { scroll_easing: 'bad' })
      end.to raise_error(Shellfie::ValidationError, /scroll_easing/)
      expect do
        described_class.new(animation: { gif_colors: 1 })
      end.to raise_error(Shellfie::ValidationError, /gif_colors/)
      expect do
        described_class.new(animation: { webp_quality: 101 })
      end.to raise_error(Shellfie::ValidationError, /webp_quality/)
      expect do
        described_class.new(animation: { webp_method: 7 })
      end.to raise_error(Shellfie::ValidationError, /webp_method/)
      expect do
        described_class.new(animation: { loop_count: 65_536 })
      end.to raise_error(Shellfie::ValidationError, /loop_count/)
      expect do
        described_class.new(animation: { apng_prediction: 'magic' })
      end.to raise_error(Shellfie::ValidationError,
                         /apng_prediction/)
    end

    it 'rejects invalid settings with the name of the setting' do
      {
        window: { width: ['600', 119], max_lines: [0], max_height: [0], margin: [-1], tab_width: [0], exact_size: [nil],
                  trim: ['no'], ansi_state: ['none'], opacity: ['1', -0.1], background_gradient: ['#000', %w[a b c], [1, 2]] },
        font: { fallback_family: [1], italic_family: [1], emoji_family: [1], line_height: [0],
                size: [0, '14', Float::NAN, Float::INFINITY] },
        animation: { typing_speed: [-1, 86_400_001], command_delay: [-1, 86_400_001], output_delay: [-1, 86_400_001],
                     final_delay: [-1, 1.5, 86_400_001], seed: [-1, 2_147_483_648], cursor_blink: [1], dither: [1],
                     gif_optimize: [1], webp_lossless: [1], gif_colors: ['8', 257], webp_quality: [-1],
                     webp_near_lossless: ['1', 101], webp_method: [-1], loop_count: [-1], framerate: [0, 121],
                     playback_speed: [0, '1', 101] },
        window_decoration: { button_size: [-1, Float::INFINITY], shadow: [1, { blur: -1 }, { offset_x: '1' },
                                                                          { offset_y: Float::NAN }, { color: 1 }] },
        limits: { max_lines: [0, 10_001], max_size: [1] }
      }.each do |section, settings|
        settings.each do |key, values|
          values.each do |value|
            expect { described_class.new(section => { key => value }) }
              .to raise_error(Shellfie::ValidationError, /#{key}/), "#{section}.#{key}: #{value.inspect}"
          end
        end
        expect { described_class.new(section => nil) }
          .to raise_error(Shellfie::ValidationError, "#{section} must be a mapping")
      end
      { window_theme: 'x', color_scheme: 'x', dark_color_scheme: 'x', title: 1, lines: 'x', frames: 'x' }.each do |key, value|
        expect { described_class.new(key => value) }.to raise_error(Shellfie::ValidationError, /#{key}/), key.to_s
      end
      frame = Struct.new(:delay)
      [frame.new(-1), frame.new(86_400_001), frame.new(1.5), 'x'].each do |value|
        expect { described_class.new(frames: [value]) }.to raise_error(Shellfie::ValidationError, /frames\[0\].delay/)
      end
    end

    it 'accepts settings at their limits' do
      [{ window: { width: 120, padding: 40, opacity: 0, background_gradient: %w[#000 #fff], margin: 0 } },
       { window_decoration: { button_size: 0, shadow: { blur: 0, offset_x: -1.5, offset_y: 2, color: '#000' } } },
       { font: { size: 0.5 } }, { limits: { max_frames: 1 }, frames: [Shellfie::Frame.new(delay: 86_400_000)] },
       { animation: { typing_speed: 0, final_delay: 86_400_000, seed: 2_147_483_647, gif_colors: 2, webp_quality: 100,
                      webp_method: 6, loop_count: 65_535, framerate: 120, playback_speed: 100 } },
       { animation: { gif_colors: 256, webp_quality: 0, webp_method: 0, loop_count: 0, framerate: 1, seed: 0 } }]
        .each { |options| expect { described_class.new(options) }.not_to raise_error, options.inspect }
    end

    it 'validates cursor style' do
      expect { described_class.new(cursor: { style: 'box' }) }.to raise_error(Shellfie::ValidationError, /cursor.style/)
    end

    it 'normalizes string keys' do
      config = described_class.new('window' => { 'width' => 800 }, 'lines' => [])

      expect(config.window[:width]).to eq(800)
    end

    it 'validates config version' do
      expect { described_class.new(version: 2) }.to raise_error(Shellfie::ValidationError, /Unsupported config version/)
    end

    it 'enforces resource limits' do
      expect do
        described_class.new(limits: { max_lines: 1 },
                            lines: [Shellfie::Line.new(output: '1'),
                                    Shellfie::Line.new(output: '2')])
      end.to raise_error(Shellfie::ResourceLimitError, /Too many lines/)
    end

    it 'limits frames and the total amount of text' do
      frames = %w[abc def].map { |output| Shellfie::Frame.new(output: output) }
      expect { described_class.new(limits: { max_frames: 1 }, frames: frames) }
        .to raise_error(Shellfie::ResourceLimitError, 'Too many frames (max 1)')

      options = { lines: [Shellfie::Line.new(output: 'abc')], frames: frames }
      total = options.values.flatten.sum { |entry| entry.to_s.length }
      expect { described_class.new(limits: { max_characters: total }, **options) }.not_to raise_error
      expect { described_class.new(limits: { max_characters: total - 1 }, **options) }
        .to raise_error(Shellfie::ResourceLimitError, /Configuration text is too large/)
    end

    it 'keeps color customization immutable' do
      config = described_class.new(colors: { background: '#000000' })

      expect(config.colors).to be_frozen
      expect(config.colors[:background]).to eq('#000000')
    end
  end

  describe '#static?' do
    it 'returns true when frames are empty' do
      config = described_class.new(lines: [])

      expect(config.static?).to be true
    end

    it 'returns false when frames are present' do
      config = described_class.new(frames: [Shellfie::Frame.new])

      expect(config.static?).to be false
    end
  end

  describe '#animated?' do
    it 'returns true when frames are present' do
      config = described_class.new(frames: [Shellfie::Frame.new])

      expect(config.animated?).to be true
    end

    it 'returns false when frames are empty' do
      config = described_class.new

      expect(config.animated?).to be false
    end
  end
end
