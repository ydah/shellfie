# frozen_string_literal: true

require 'spec_helper'
require 'stringio'
require 'tmpdir'
require 'shellfie/output_writer'

RSpec.describe Shellfie::OutputWriter do
  it 'gives outputs the permissions of a plain write and keeps those of an existing file' do
    skip 'Windows has no POSIX permissions' if Gem.win_platform?

    Dir.mktmpdir('shellfie-output-writer-spec') do |dir|
      plain = File.join(dir, 'plain.txt')
      output = File.join(dir, 'output.txt')
      File.write(plain, 'plain')
      write = -> { described_class.write(output, extension: 'txt') { |path| File.write(path, 'new') } }

      write.call
      expect(File.stat(output).mode).to eq(File.stat(plain).mode)

      File.chmod(0o640, output)
      write.call
      expect(File.stat(output).mode & 0o777).to eq(0o640)
    end
  end

  it 'writes to nested paths, an IO, or a string' do
    Dir.mktmpdir('shellfie-output-writer-spec') do |dir|
      Dir.chdir(dir) do
        temporary = []
        write = lambda do |path, **options|
          described_class.write(path, extension: 'bin', **options) do |file|
            temporary << file
            File.binwrite(file, "\x00\r\n\xff")
          end
        end

        expect(write.call('a/b/out.bin')).to eq('a/b/out.bin')
        expect(write.call('out.bin')).to eq('out.bin')
        expect([File.binread('a/b/out.bin'), File.binread('out.bin')]).to all(eq("\x00\r\n\xff".b))
        expect(write.call('-')).to eq("\x00\r\n\xff".b)
        io = StringIO.new(''.b)
        expect(write.call('-', io: io)).to eq('-')
        expect(io.string).to eq("\x00\r\n\xff".b)
        expect(Dir.children('.')).to contain_exactly('a', 'out.bin')
        expect(temporary.select { |file| File.exist?(file) }).to eq([])
        expect(temporary.map { |file| File.extname(file) }.uniq).to eq(['.bin'])
      end
    end
  end

  it 'does not write into a directory that has the name of the output' do
    Dir.mktmpdir('shellfie-output-writer-spec') do |dir|
      expect { |block| described_class.write(dir, extension: 'txt', &block) }
        .to raise_error(Shellfie::FileSystemError, "Output path is a directory: #{dir}")
      expect(Dir.children(dir)).to eq([])
    end
  end

  it 'keeps an existing output intact when generation fails' do
    Dir.mktmpdir('shellfie-output-writer-spec') do |dir|
      output = File.join(dir, 'output.txt')
      File.write(output, 'original')

      expect do
        described_class.write(output, extension: 'txt') do |temporary_path|
          File.write(temporary_path, 'partial')
          raise 'injected failure'
        end
      end.to raise_error('injected failure')

      expect(File.read(output)).to eq('original')
      expect(Dir.children(dir)).to eq(['output.txt'])
    end
  end

  it 'keeps an existing output intact when interrupted' do
    Dir.mktmpdir('shellfie-output-writer-spec') do |dir|
      output = File.join(dir, 'output.txt')
      File.write(output, 'original')

      expect do
        described_class.write(output, extension: 'txt') do |temporary_path|
          File.write(temporary_path, 'partial')
          raise Interrupt
        end
      end.to raise_error(Interrupt)

      expect(File.read(output)).to eq('original')
      expect(Dir.children(dir)).to eq(['output.txt'])
    end
  end
end
