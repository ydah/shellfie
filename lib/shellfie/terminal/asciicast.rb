# frozen_string_literal: true

require 'json'

module Shellfie
  module Terminal
    # Events are { text:, delay: } with the delay in seconds after the text.
    module Asciicast
      module_function

      def dump(columns:, rows:, title:, events:)
        header = { version: 2, width: columns, height: rows, title: title, env: { 'TERM' => 'xterm-256color' } }
        elapsed = 0.0
        lines = events.map do |event|
          line = [elapsed.round(6), 'o', event[:text]]
          elapsed += event[:delay]
          line
        end
        lines << [elapsed.round(6), 'o', ''] if events.any? && events.last[:delay].positive?
        [header, *lines].map { |line| "#{JSON.generate(line)}\n" }.join
      end
    end
  end
end
