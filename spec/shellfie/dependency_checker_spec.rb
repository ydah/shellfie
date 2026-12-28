# frozen_string_literal: true

require 'spec_helper'
require 'fileutils'
require 'tmpdir'
require 'shellfie/dependency_checker'

RSpec.describe Shellfie::DependencyChecker do
  it 'only requires the formats that ImageMagick itself writes' do
    expect(described_class.send(:required_formats)).to contain_exactly('PNG', 'GIF', 'WEBP')
  end

  it 'smoke tests rendering and reports the active security policy' do
    details = described_class.imagemagick_details
    checks = described_class.doctor

    expect(details).to include(:render_ok, :policy)
    expect(checks.map { |check| check[:name] }).to include('Image render', 'Security policy')
  end

  describe 'with other tools installed' do
    # A copy, so that the paths remembered by the real module stay untouched.
    let(:checker) do
      described_class.dup.tap do |copy|
        copy.instance_variable_set(:@imagemagick_path, nil)
        copy.instance_variable_set(:@ffmpeg_path, nil)
      end
    end

    before { skip 'Uses shell scripts as programs' if Gem.win_platform? }

    around do |example|
      path = ENV.fetch('PATH', nil)
      Dir.mktmpdir do |dir|
        @directory = dir
        ENV['PATH'] = [File.join(dir, 'first'), File.join(dir, 'second')].join(File::PATH_SEPARATOR)
        Dir.chdir(dir) { example.run }
      end
    ensure
      ENV['PATH'] = path
    end

    def program(name, script, mode: 0o755)
      path = File.join(@directory, name)
      FileUtils.mkdir_p(File.dirname(path))
      File.write(path, "#!/bin/sh\n#{script}\n")
      File.chmod(mode, path)
      path
    end

    def results
      checker.doctor(output_dir: @directory).to_h { |check| [check[:name], [check[:detail], check[:ok]]] }
    end

    it 'finds ImageMagick by its version, not only by its name' do
      program('first/convert', 'echo "disk converter"')
      program('first/magick', 'echo ImageMagick', mode: 0o644)
      FileUtils.mkdir_p(File.join(@directory, 'second/magick'))
      expect(checker.imagemagick_available?).to be(false)
      expect { checker.ensure_imagemagick }.to raise_error(Shellfie::DependencyError, /ImageMagick not found/)

      path = program('second/convert', 'echo "Version: ImageMagick 6"')
      expect(checker.imagemagick_path).to eq(path)
      expect { checker.ensure_imagemagick }.not_to raise_error
    end

    it 'finds ffmpeg and its version' do
      expect(checker.ffmpeg_version).to be_nil
      expect { checker.ensure_ffmpeg }.to raise_error(Shellfie::DependencyError, /ffmpeg not found/)

      path = program('second/ffmpeg', 'echo " ffmpeg version 7 "; echo more')
      expect([checker.ffmpeg_path, checker.ffmpeg_version]).to eq([path, 'ffmpeg version 7'])
      expect { checker.ensure_ffmpeg }.not_to raise_error
    end

    it 'reports missing tools' do
      expect(results).to include(
        'ImageMagick' => ['not found', false], 'Image formats' => ['unavailable', false], 'Image render' => ['failed', false],
        'Fonts' => ['0', false], 'Security policy' => ['unavailable', false],
        'ffmpeg (optional)' => ['not found; required only for APNG/MP4/WebM', true], 'Writable output' => [@directory, true]
      )
    end

    it 'reports what the installed tools support' do
      program('first/ffmpeg', 'echo ffmpeg 7')
      program('first/magick', <<~'SH')
        case "$*" in
          -version) echo "Version: ImageMagick 7" ;;
          "-list format") printf '      PNG* rw-   text\n      GIF  rw+\n' ;;
          "-list policy") printf '  Policy: Path\n  Policy: Coder\n' ;;
          "-list font") exit 1 ;;
          *) for file; do :; done; printf '\211PNG\r\n\032\nrest' > "$file" ;;
        esac
      SH
      expect(results).to include(
        'ImageMagick' => ['Version: ImageMagick 7', true], 'Image formats' => ['PNG, GIF', false],
        'Image render' => ['1x1 PNG generated', true], 'Security policy' => ['2 rules loaded', true],
        'ffmpeg (optional)' => ['ffmpeg 7', true]
      )
    end

    it 'does not trust images from a failing or silent program' do
      ["printf '\\211PNG\\r\\n\\032\\n' > \"$file\"; exit 1", ':'].each do |command|
        program('first/magick', "[ \"$1\" = -version ] && echo ImageMagick && exit; for file; do :; done; #{command}")
        expect(results['Image render']).to eq(['failed', false])
      end
    end
  end
end
