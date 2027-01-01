# frozen_string_literal: true

begin
  require 'pty'
rescue LoadError
  # PTY is unavailable on Windows; `run` reports this before it gets here.
end
require 'io/console'
require 'shellwords'
require_relative '../session/recording'
require_relative '../session/runner'

module Shellfie
  class CLI
    # Runs one program in a terminal, so that it prints colors, and returns what it printed.
    module Program
      COLUMNS = 100
      ROWS = 40
      # Nobody can answer a pager.
      ENVIRONMENT = { 'TERM' => 'xterm-256color', 'COLORTERM' => 'truecolor', 'PAGER' => 'cat', 'GIT_PAGER' => 'cat',
                      'COLUMNS' => nil, 'LINES' => nil, 'NO_COLOR' => nil }.freeze

      # Shells do not change `=`, `%`, and `~` inside of a word, such as --color=always and HEAD~2.
      PLAIN_ARGUMENT = %r{\A[[[:word:]].,:+/@%-](?:[[[:word:]].,:+/@%=-]|(?<=[[:word:]])~)*\z}
      private_constant :PLAIN_ARGUMENT

      module_function

      # A single argument is a shell command line; several are a program and its arguments.
      def command_line(program)
        return program.first if program.size == 1

        program.map do |argument|
          next argument if argument.match?(PLAIN_ARGUMENT)

          argument.empty? || argument.include?("'") ? Shellwords.escape(argument) : "'#{argument}'"
        end.join(' ')
      end

      # Plays the events below the command. Titles and prompts are the ones of still images.
      def recording(events, command:, columns:, rows:, prompt: nil, title: nil, idle_limit: nil, framerate: nil)
        events = Terminal::Asciicast.limit_idle(events, idle_limit) if idle_limit
        first = { text: "#{prompt || TextInput::PROMPT}#{command.gsub(/\r?\n/, "\r\n")}\r\n", delay: 0.0, visible: true }
        limit = Config::DEFAULTS[:limits][:max_characters] - first[:text].length
        events = Terminal::Asciicast.fit_frames([first, *events], columns, rows, limit: limit, framerate: framerate)
        Session::Recording.new(columns: columns, rows: rows, title: title || 'Terminal', events: events)
      end

      # Returns what the program printed as events of a recording, and the Process::Status.
      def run(program, columns:, rows:, max_bytes: Parser::MAX_INCLUDE_BYTES)
        PTY.open do |terminal, child|
          child.winsize = [rows, columns]
          arguments = program.size == 1 ? program : [[program.first, program.first], *program.drop(1)]
          pid = Process.spawn(ENVIRONMENT, *arguments, in: File::NULL, out: child, err: child, pgroup: true)
          waiter = Process.detach(pid)
          begin
            [read(terminal, waiter, max_bytes), waiter.value]
          ensure
            stop(pid, waiter)
          end
        end
      rescue Errno::ENOENT, Errno::EACCES
        raise ExecutionError, "Command not found: #{program.first}"
      end

      # The child side stays open here, because macOS drops unread output soon after the last program closes it.
      # So the terminal never ends: the program has ended, and nothing more arrives.
      def read(terminal, waiter, limit)
        output = [[now, '']]
        size = 0
        pending = ''.b
        loop do
          finished = !waiter.alive?
          if terminal.wait_readable(finished ? 0.01 : 0.05)
            chunk = pending + terminal.readpartial(65_536)
            size += chunk.bytesize - pending.bytesize
            raise ExecutionError, "Command printed too much #{TextInput.size_hint(limit)}" if size > limit

            pending = chunk[Session::Runner::INCOMPLETE_UTF8] || ''.b
            output << [now, chunk.byteslice(0, chunk.bytesize - pending.bytesize)]
          elsif finished
            break
          end
        end
        events(output << [now, pending])
      end

      def events(output)
        output.each_with_index.map do |(time, text), index|
          following = output[index + 1]&.first || time
          { text: text.dup.force_encoding(Encoding::UTF_8).scrub, delay: following - time, visible: true }
        end
      end

      def now
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def stop(pid, waiter)
        return unless waiter.alive?

        Process.kill(:TERM, -pid)
        return if waiter.join(1)

        Process.kill(:KILL, -pid)
        waiter.join
      rescue Errno::ESRCH, Errno::EPERM
        nil
      end
      private_class_method :read, :events, :now, :stop
    end
  end
end
