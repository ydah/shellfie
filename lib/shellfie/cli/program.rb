# frozen_string_literal: true

begin
  require 'pty'
rescue LoadError
  # PTY is unavailable on Windows; `run` reports this before it gets here.
end
require 'io/console'
require 'shellwords'

module Shellfie
  class CLI
    # Runs one program in a terminal, so that it prints colors, and returns what it printed.
    module Program
      COLUMNS = 100
      ROWS = 40
      # Nobody can answer a pager.
      ENVIRONMENT = { 'TERM' => 'xterm-256color', 'COLORTERM' => 'truecolor', 'PAGER' => 'cat', 'GIT_PAGER' => 'cat',
                      'COLUMNS' => nil, 'LINES' => nil, 'NO_COLOR' => nil }.freeze

      module_function

      # A single argument is a shell command line; several are a program and its arguments.
      def command_line(program)
        return program.first if program.size == 1

        program.map do |argument|
          escaped = Shellwords.escape(argument)
          escaped == argument || argument.empty? || argument.include?("'") ? escaped : "'#{argument}'"
        end.join(' ')
      end

      # Returns the output and the Process::Status.
      def run(program)
        PTY.open do |terminal, child|
          child.winsize = [ROWS, COLUMNS]
          arguments = program.size == 1 ? program : [[program.first, program.first], *program.drop(1)]
          pid = Process.spawn(ENVIRONMENT, *arguments, in: File::NULL, out: child, err: child, pgroup: true)
          child.close
          waiter = Process.detach(pid)
          begin
            [read(terminal, waiter), waiter.value]
          ensure
            stop(pid) if waiter.alive?
          end
        end
      rescue Errno::ENOENT, Errno::EACCES
        raise ExecutionError, "Command not found: #{program.first}"
      end

      # Background processes can keep the terminal open, so the end of the program counts once nothing more arrives.
      def read(terminal, waiter)
        output = +''.b
        loop do
          finished = !waiter.alive?
          if terminal.wait_readable(0.1)
            output << terminal.readpartial(65_536)
            raise ExecutionError, "Command printed more than #{Parser::MAX_INCLUDE_BYTES} bytes" if output.bytesize > Parser::MAX_INCLUDE_BYTES
          elsif finished
            return output
          end
        end
      rescue EOFError, Errno::EIO
        output
      end

      def stop(pid)
        Process.kill(:TERM, -pid)
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
      private_class_method :read, :stop
    end
  end
end
