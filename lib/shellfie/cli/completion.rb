# frozen_string_literal: true

require 'shellwords'

module Shellfie
  class CLI
    # Builds shell completion scripts from the option parsers, so new options complete without extra work.
    module Completion
      SHELLS = %w[bash zsh fish powershell].freeze
      FORMATS = {
        'compile' => %w[json yaml],
        'validate' => %w[text json sarif junit]
      }.freeze

      module_function

      def script(shell)
        case shell
        when 'bash' then bash
        when 'zsh' then zsh
        when 'fish' then fish
        when 'powershell', 'pwsh' then powershell
        else raise ValidationError, 'completion shell must be bash, zsh, fish, or powershell'
        end
      end

      # Each option is { names: ['--theme', '-t'], description:, argument: true, values: ['macos', ...] }.
      def options(command)
        OptionParser.switches(command).map do |switch|
          {
            names: switch.long + switch.short,
            description: switch.desc.join(' '),
            argument: !switch.arg.nil?,
            values: option_values(command, switch.long.first)
          }
        end
      end

      def option_values(command, name)
        case name
        when '--theme' then Themes::Registry.available_themes
        when '--color-scheme', '--dark-color-scheme' then Themes::Registry.available_color_schemes
        when '--format' then FORMATS.fetch(command, Generate::SUPPORTED_FORMATS)
        when '--template' then Authoring::TEMPLATE_NAMES
        when '--preset' then Generate::ASPECT_PRESETS.keys
        when '--scale' then %w[1 2 3]
        when '--overflow' then %w[clip wrap scroll]
        else []
        end
      end

      def commands
        OptionParser::COMMANDS
      end

      # Maps "COMMAND PREVIOUS_WORD" to the words that can follow it.
      def values
        commands.keys.each_with_object('completion completion' => SHELLS, 'schema schema' => %w[1 2]) do |command, result|
          options(command).reject { |option| option[:values].empty? }.each do |option|
            option[:names].each { |name| result["#{command} #{name}"] = option[:values] }
          end
        end
      end

      def option_names
        commands.keys.to_h { |command| [command, options(command).flat_map { |option| option[:names] }] }
                .reject { |_command, names| names.empty? }
      end

      def cases(table)
        table.map { |pattern, words| "      '#{pattern}') #{yield words} ;;" }.join("\n")
      end

      def bash
        <<~BASH
          _shellfie() {
            local cur="${COMP_WORDS[COMP_CWORD]}" prev="${COMP_WORDS[COMP_CWORD-1]}" words=''
            if [ "$COMP_CWORD" -eq 1 ]; then
              words='#{commands.keys.join(' ')}'
            elif [ "${cur#-}" != "$cur" ]; then
              case "${COMP_WORDS[1]}" in
          #{cases(option_names) { |words| "words='#{words.join(' ')}'" }}
              esac
            else
              case "${COMP_WORDS[1]} $prev" in
          #{cases(values) { |words| "words='#{words.join(' ')}'" }}
              esac
            fi
            COMPREPLY=($(compgen -W "$words" -- "$cur"))
          }
          complete -o default -F _shellfie shellfie shf
        BASH
      end

      def zsh
        described = commands.keys.to_h do |command|
          [command, options(command).flat_map { |option| option[:names].map { |name| [name, option[:description]] } }]
        end
        <<~ZSH
          #compdef shellfie shf
          _shellfie() {
            local -a items
            if (( CURRENT == 2 )); then
              items=(#{zsh_items(commands)})
              _describe command items
            elif [[ "$PREFIX" == -* ]]; then
              case "$words[2]" in
          #{cases(described.reject { |_command, pairs| pairs.empty? }) { |pairs| "items=(#{zsh_items(pairs)})" }}
              esac
              _describe -o option items
            else
              case "$words[2] $words[CURRENT-1]" in
          #{cases(values) { |words| "items=(#{words.join(' ')})" }}
              esac
              if (( $#items )); then compadd -a items; else _files; fi
            fi
          }
          if [ "$funcstack[1]" = _shellfie ]; then _shellfie "$@"; else compdef _shellfie shellfie shf; fi
        ZSH
      end

      def zsh_items(pairs)
        pairs.map { |name, description| Shellwords.escape("#{name}:#{description}") }.join(' ')
      end

      def fish
        lines = commands.map do |command, description|
          "complete -c shellfie -n __fish_use_subcommand -f -a #{command} -d #{Shellwords.escape(description)}"
        end
        { 'completion' => SHELLS, 'schema' => %w[1 2] }.each do |command, words|
          lines << "complete -c shellfie -n '__fish_seen_subcommand_from #{command}' -f -a '#{words.join(' ')}'"
        end
        commands.each_key { |command| options(command).each { |option| lines << fish_option(command, option) } }
        (lines << 'complete -c shf -w shellfie').join("\n")
      end

      def fish_option(command, option)
        names = option[:names].map { |name| name.start_with?('--') ? "-l #{name[2..]}" : "-s #{name[1..]}" }
        argument = option[:values].empty? ? '-r' : "-x -a '#{option[:values].join(' ')}'" if option[:argument]
        ["complete -c shellfie -n '__fish_seen_subcommand_from #{command}'", *names, argument,
         "-d #{Shellwords.escape(option[:description])}"].compact.join(' ')
      end

      def powershell
        <<~POWERSHELL
          Register-ArgumentCompleter -Native -CommandName shellfie,shf -ScriptBlock {
            param($wordToComplete, $commandAst, $cursorPosition)
            $options = @{
          #{powershell_entries(option_names)}
            }
            $values = @{
          #{powershell_entries(values)}
            }
            $words = @($commandAst.CommandElements | ForEach-Object { "$_" })
            if ($wordToComplete) { $words = @($words | Select-Object -SkipLast 1) }
            $candidates = if ($words.Count -eq 1) { '#{commands.keys.join(' ')}' }
              elseif ("$wordToComplete".StartsWith('-')) { $options[$words[1]] }
              else { $values["$($words[1]) $($words[-1])"] }
            "$candidates".Split(' ') | Where-Object { $_ -and $_ -like "$wordToComplete*" }
          }
        POWERSHELL
      end

      def powershell_entries(table)
        table.map { |key, words| "    '#{key}' = '#{words.join(' ')}'" }.join("\n")
      end
    end
  end
end
