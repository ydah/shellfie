# frozen_string_literal: true

require 'fileutils'
require 'tempfile'
require 'tmpdir'
require_relative 'errors'

module Shellfie
  module OutputWriter
    class << self
      def write(path, extension:, io: nil)
        raise FileSystemError, "Output path is a directory: #{path}" if !stdout?(path) && File.directory?(path)

        FileUtils.mkdir_p(output_directory(path)) unless stdout?(path)
        temp = Tempfile.new(['shellfie', ".#{extension}"], output_directory(path), binmode: true)
        temp.close
        yield temp.path

        if stdout?(path)
          return File.binread(temp.path) unless io

          File.open(temp.path, 'rb') { |source| IO.copy_stream(source, io) }
          return path
        end

        File.chmod(output_mode(path), temp.path)
        FileUtils.mv(temp.path, path)
        path
      ensure
        if temp
          temp.close unless temp.closed?
          FileUtils.rm_f(temp.path)
        end
      end

      private

      # Tempfile creates private files; outputs should get the permissions a plain write would give them.
      def output_mode(path)
        File.file?(path) ? File.stat(path).mode & 0o777 : 0o666 & ~File.umask
      end

      def stdout?(path)
        path == '-'
      end

      def output_directory(path)
        return Dir.tmpdir if stdout?(path)

        directory = File.dirname(path)
        directory == '.' ? Dir.pwd : directory
      end
    end
  end
end
