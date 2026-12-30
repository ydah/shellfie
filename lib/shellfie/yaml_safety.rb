# frozen_string_literal: true

require_relative 'errors'

# Loading the YAML parser takes longer than rendering a small image, and only configurations need it.
autoload :Psych, 'psych'
autoload :YAML, 'yaml'

module Shellfie
  module YAMLSafety
    MAX_DEPTH = 100
    MAX_NODES = 100_000

    module_function

    def annotate_validation_error(error, documents, provenance: {})
      annotated = error_from_provenance(error, documents, provenance)
      return annotated if annotated

      annotated = error_from_documents(error, documents)
      return annotated if annotated

      path = documents.first&.first
      error.class.new(path ? "#{path}: #{error.message}" : error.message)
    end

    def error_from_provenance(error, documents, provenance)
      target = validation_path(error.message)
      origin = provenance[target] if target
      return unless origin

      path, local_path = origin
      content = documents.assoc(path)&.last
      location = location_for_path(content, local_path) if content
      error.class.new("#{path}:#{location[0]}:#{location[1]}: #{error.message}") if location
    end

    def error_from_documents(error, documents)
      documents.each do |path, content|
        next unless path && content

        location = validation_location(content, error.message)
        return error.class.new("#{path}:#{location[0]}:#{location[1]}: #{error.message}") if location
      end
      nil
    end

    def read_file(path, max_bytes:, label: 'Configuration')
      raise ParseError, "#{label} file not found: #{path}" unless File.file?(path)

      content = File.open(path, 'rb') { |file| file.read(max_bytes + 1).to_s }
      raise ParseError, "#{label} file is too large: #{path} (max #{max_bytes} bytes)" if content.bytesize > max_bytes

      content
    end

    def load_file(path, max_bytes:, label: 'Configuration', symbolize_names: true)
      parse(read_file(path, max_bytes: max_bytes, label: label), path: path, symbolize_names: symbolize_names)
    end

    def parse(content, path: nil, symbolize_names: true)
      value = validate_tree(YAML.safe_load(content, symbolize_names: symbolize_names, aliases: true))
      reject_ignored_parts(content, path)
      value
    rescue Psych::SyntaxError => e
      raise error_at(path, e.line, e.column, "Invalid YAML syntax: #{[e.problem, e.context].compact.join(' ')}")
    rescue Psych::DisallowedClass => e
      # The scalars that YAML turns into dates, times, and symbols.
      scalar = YAML.parse(content).grep(Psych::Nodes::Scalar).find { |node| node.plain && node.value.match?(/\A(?:\d{4}-\d\d?-\d\d?(?:\z|[Tt\s])|:.)/) }
      raise ParseError, "#{"#{path}: " if path}Invalid YAML syntax: #{e.message}" unless scalar

      raise error_at(path, scalar.start_line + 1, scalar.start_column + 1, "Put quotes around #{scalar.value} to use it as text")
    rescue Psych::Exception => e
      raise ParseError, "#{"#{path}: " if path}Invalid YAML syntax: #{e.message}"
    end

    def error_at(path, line, column, message)
      ParseError.new(path ? "#{path}:#{line}:#{column}: #{message}" : "#{message} at line #{line} column #{column}")
    end

    # YAML.safe_load silently drops all but the first document and all but the last of equal keys.
    def reject_ignored_parts(content, path)
      stack = YAML.parse_stream(content).children.reject { |document| document.root.is_a?(Psych::Nodes::Scalar) && document.root.value.empty? }
      second = stack[1]
      raise error_at(path, second.start_line + 1, second.start_column + 1, 'Only one YAML document is allowed in a file') if second

      until stack.empty?
        node = stack.pop
        reject_repeated_key(node, path) if node.is_a?(Psych::Nodes::Mapping)
        stack.concat(node.children) if node.children
      end
    end

    def reject_repeated_key(mapping, path)
      keys = mapping.children.each_slice(2).map(&:first).select { |key| key.is_a?(Psych::Nodes::Scalar) && key.value != '<<' }
      return if keys.uniq(&:value).size == keys.size

      key = keys.group_by(&:value).values.find { |same| same.size > 1 }[1]
      raise error_at(path, key.start_line + 1, key.start_column + 1, "Repeated key: #{key.value}")
    end

    def validate_tree(value)
      active = {}
      nodes = 0
      stack = [[value, 0, false]]

      until stack.empty?
        node, depth, leaving = stack.pop
        next unless node.is_a?(Hash) || node.is_a?(Array)

        if leaving
          active.delete(node.object_id)
          next
        end

        raise ParseError, 'YAML aliases must not contain cycles' if active[node.object_id]
        raise ParseError, "YAML nesting is too deep (max #{MAX_DEPTH})" if depth > MAX_DEPTH

        nodes += 1
        raise ParseError, "YAML structure is too large (max #{MAX_NODES} collections)" if nodes > MAX_NODES

        active[node.object_id] = true
        stack << [node, depth, true]
        children = node.is_a?(Hash) ? node.flat_map { |key, nested| [key, nested] } : node
        children.reverse_each { |child| stack << [child, depth + 1, false] }
      end

      value
    end

    def validation_location(content, message)
      locations = locations_in(content)
      target = validation_path(message)
      return locations[target] if target && locations[target]

      locations.sort_by { |path, _location| -path.size }.each do |path, location|
        return location if message.include?(format_path(path))
      end
      nil
    rescue Psych::Exception
      nil
    end

    def location_for_path(content, path)
      locations = locations_in(content)
      locations[path] || locations[path[0...-1]]
    rescue Psych::Exception
      nil
    end

    def locations_in(content)
      document = Psych.parse(content)
      {}.tap { |locations| collect_locations(document.root, [], locations) if document }
    end

    def collect_locations(node, path, locations)
      case node
      when Psych::Nodes::Mapping
        node.children.each_slice(2) do |key, value|
          next unless key.respond_to?(:value)

          child_path = path + [key.value.to_sym]
          locations[child_path] = [key.start_line + 1, key.start_column + 1]
          collect_locations(value, child_path, locations)
        end
      when Psych::Nodes::Sequence
        node.children.each_with_index { |child, index| collect_locations(child, path + [index], locations) }
      end
    end

    def validation_path(message)
      if (match = /Unknown (.+?) key\(s\):\s*([^,\s]+)/.match(message))
        prefix = match[1] == 'configuration' ? [] : parse_path(match[1])
        return prefix + [match[2].to_sym]
      end

      explicit = message[/\b(?:steps|outputs|frames|lines)\[\d+\](?:\.[a-z_]+)*|\b(?:terminal|render|window|font|animation|cursor|limits)\.[a-z_]+/]
      return parse_path(explicit) if explicit

      {
        'Session config version' => [:version], 'mode must' => [:mode], 'Invalid theme' => [:theme],
        'redaction' => [:redact], 'requires' => [:requires], 'terminal.env' => %i[terminal env],
        'title must' => [:title], 'headless must' => [:headless]
      }.each { |fragment, path| return path if message.include?(fragment) }
      nil
    end

    def parse_path(value)
      value.to_s.scan(/[A-Za-z_][A-Za-z0-9_]*|\d+/).map { |part| part.match?(/\A\d+\z/) ? part.to_i : part.to_sym }
    end

    def format_path(path)
      path.each_with_object(+'') do |part, result|
        if part.is_a?(Integer)
          result << "[#{part}]"
        else
          result << '.' unless result.empty?
          result << part.to_s
        end
      end
    end
  end
end
