# frozen_string_literal: true

require "thor"
require "yaml"

module Suma
  module Cli
    # S7 corpus query command group: thin Thor adapter around
    # +Suma::Query+. Option validation, output format selection
    # (terminal/json/yaml), and exit-code mapping live here; all corpus
    # knowledge lives in the deep module.
    #
    # Exit codes: 0 on hit, 1 on unknown schema/element/name or
    # disconnected path (Thor::Error), 2 on usage errors.
    class Query < Thor
      OUTPUT_FORMATS = %w[terminal json yaml].freeze
      NO_VALUE = "(none)"

      def self.exit_on_failure?
        true
      end

      # Options shared by every subcommand; declared once here and
      # replayed on each command so the surfaces cannot drift.
      def self.common_options
        option :manifest, type: :string, banner: "SCHEMAS_YAML",
                          desc: "Schema manifest YAML (required)"
        option :urn, type: :string, banner: "URN",
                     desc: "Corpus URN base; enables URN output and " \
                           "URN-form input for entity"
        option :format, type: :string, default: "terminal",
                        desc: "Output format: terminal, json, yaml"
      end

      desc "entity SCHEMA.ENTITY",
           "Show an entity: supertypes, subtypes, attributes, where " \
           "rules, interfaces"
      common_options
      def entity(ref)
        perform { |query| query.entity(ref) }
      end

      desc "usages NAME",
           "Find every declaration site referencing NAME across the corpus"
      common_options
      def usages(name)
        perform { |query| query.usages(name) }
      end

      desc "schema SCHEMA_ID",
           "Show a schema: element counts, interfaces, closure, dependents"
      common_options
      def schema(schema_id)
        perform { |query| query.schema(schema_id) }
      end

      desc "path FROM TO",
           "Show the shortest directed interface path between two schemas"
      common_options
      def path(from, to)
        perform { |query| query.path(from, to) }
      end

      desc "search PATTERN",
           "Search declared element names (case-insensitive substring, or " \
           "--regex)"
      common_options
      option :kind, type: :string,
                    desc: "Filter by declaration kind (entity, type, " \
                          "function, rule, constant, ...)"
      option :regex, type: :boolean, default: false,
                     desc: "Treat PATTERN as a case-insensitive regular " \
                           "expression"
      def search(pattern)
        perform do |query|
          query.search(pattern, kind: options[:kind], regex: options[:regex])
        end
      end

      private

      def perform
        format = output_format!
        manifest = manifest_path!
        query = Suma::Query.new(manifest_file: manifest, urn: options[:urn])
        payload = yield(query)
        puts render_payload(payload, format)
      rescue Suma::Query::NotFoundError => e
        raise Thor::Error, e.message
      rescue Suma::Query::UsageError => e
        usage_error!(e.message)
      end

      def output_format!
        format = options[:format].to_s
        return format if OUTPUT_FORMATS.include?(format)

        usage_error!(
          "unknown format: #{format} (expected: " \
          "#{OUTPUT_FORMATS.join(', ')})",
        )
      end

      def manifest_path!
        path = options[:manifest].to_s
        usage_error!("--manifest SCHEMAS_YAML is required") if path.empty?
        usage_error!("manifest not found: #{path}") unless File.file?(path)
        path
      end

      def usage_error!(message)
        Utils.log "query: #{message}"
        exit 2
      end

      def render_payload(payload, format)
        case format
        when "json" then CanonicalJson.dump(payload)
        when "yaml" then YAML.dump(CanonicalJson.canonicalize(payload))
        else terminal(payload)
        end
      end

      def terminal(payload)
        case payload["kind"]
        when "entity" then terminal_entity(payload)
        when "usages" then terminal_usages(payload)
        when "schema" then terminal_schema(payload)
        when "path" then terminal_path(payload)
        when "search" then terminal_search(payload)
        end
      end

      def terminal_entity(payload)
        lines = entity_header_lines(payload)
        lines.concat(supertype_lines(payload["supertypes"]))
        lines << "subtypes: #{list_text(payload['subtypes'])}"
        lines.concat(entity_section_lines(payload))
        lines.join("\n")
      end

      def entity_header_lines(payload)
        lines = ["entity #{payload['schema']}.#{payload['id']}"]
        lines << "source: #{payload['source']}" if payload["source"]
        lines << "urn: #{payload['urn']}" if payload["urn"]
        lines << "abstract: #{payload['abstract']}"
        lines
      end

      def entity_section_lines(payload)
        attribute_lines(payload) + where_rule_lines(payload) +
          interface_lines(payload)
      end

      def attribute_lines(payload)
        entries = payload["attributes"].map { |a| attribute_line(a) }
        section_lines("attributes", entries)
      end

      def where_rule_lines(payload)
        entries = payload["where_rules"].map do |rule|
          "#{rule['id']} : #{rule['expression']}"
        end
        section_lines("where rules", entries)
      end

      def interface_lines(payload)
        entries = payload["interfaces"].map { |edge| interface_line(edge) }
        section_lines("interfaces", entries)
      end

      def supertype_lines(supertypes)
        [
          "supertypes (direct): #{list_text(supertypes['direct'])}",
          "supertypes (transitive): #{list_text(supertypes['transitive'])}",
        ]
      end

      def attribute_line(attribute)
        kind = attribute["attribute_kind"]
        type = attribute["type"].to_s
        line = "#{attribute['id']} : #{attribute_body(kind, attribute, type)}"
        suffix = attribute_suffix(kind, attribute["expression"])
        suffix ? "#{line} #{suffix}" : line
      end

      def attribute_suffix(kind, expression)
        return nil unless expression

        case kind
        when "DERIVED" then ":= #{expression}"
        when "INVERSE" then "FOR #{expression}"
        end
      end

      def attribute_body(kind, attribute, type)
        case kind
        when "DERIVED" then "DERIVE #{type}"
        when "INVERSE" then "INVERSE #{type}"
        else attribute["optional"] ? "OPTIONAL #{type}" : type
        end
      end

      def interface_line(edge)
        text = "#{edge['kind']} FROM #{edge['target']}"
        items = edge["items"] || []
        items.empty? ? text : "#{text} (#{items.join(', ')})"
      end

      def terminal_usages(payload)
        lines = ["usages of #{payload['name']} (#{payload['total']})"]
        return lines + [NO_VALUE] if payload["schemas"].empty?

        payload["schemas"].each do |group|
          lines << "#{group['schema']} (#{group['file']})"
          lines.concat(usage_owner_lines(group))
        end
        lines.join("\n")
      end

      def usage_owner_lines(group)
        group["owners"].flat_map do |owner|
          ["  #{owner['owner_kind']} #{owner['owner']}",
           *owner["usages"].map { |usage| "    #{usage_text(usage)}" }]
        end
      end

      def usage_text(usage)
        usage["member"] ? "#{usage['kind']} #{usage['member']}" : usage["kind"]
      end

      def terminal_schema(payload)
        lines = schema_header_lines(payload)
        lines.concat(schema_element_lines(payload))
        closure = list_text(payload["dependency_closure"])
        lines << "dependency closure: #{closure}"
        lines << "dependents: #{list_text(payload['dependents'])}"
        lines.join("\n")
      end

      def schema_header_lines(payload)
        lines = ["schema #{payload['id']}"]
        lines << "source: #{payload['source']}" if payload["source"]
        lines << "urn: #{payload['urn']}" if payload["urn"]
        lines
      end

      def schema_element_lines(payload)
        counts = payload["counts"].map { |kind, count| "#{kind}: #{count}" }
        section_lines("elements", counts) + interface_lines(payload)
      end

      def terminal_path(payload)
        hops = payload["length"] == 1 ? "hop" : "hops"
        [
          "path #{payload['from']} -> #{payload['to']} " \
          "(#{payload['length']} #{hops})",
          payload["path"].join(" -> "),
        ].join("\n")
      end

      def terminal_search(payload)
        filter = payload["filter"] ? ", kind: #{payload['filter']}" : ""
        matches = payload["total"] == 1 ? "match" : "matches"
        lines = ["search #{payload['pattern'].inspect} " \
                 "(#{payload['total']} #{matches}#{filter})"]
        payload["matches"].each do |match|
          lines << match_line(match)
        end
        lines.join("\n")
      end

      def match_line(match)
        line = "#{match['schema']}.#{match['element']} (#{match['kind']})"
        match["urn"] ? "#{line} #{match['urn']}" : line
      end

      def section_lines(title, entries)
        return ["#{title}: #{NO_VALUE}"] if entries.empty?

        ["#{title}:", *entries.map { |entry| "  #{entry}" }]
      end

      def list_text(values)
        values.empty? ? NO_VALUE : values.join(", ")
      end
    end
  end
end
