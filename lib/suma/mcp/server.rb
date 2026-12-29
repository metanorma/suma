# frozen_string_literal: true

require "json"

module Suma
  module Mcp
    # Deep module of the S8 MCP server: JSON-RPC 2.0 dispatch and the
    # corpus tool/resource surface.
    #
    # {#handle} is a pure JSON-Hash => JSON-Hash function (nil for
    # notifications); {#run} wraps it in a newline-delimited stdio loop
    # where diagnostics never touch stdout. Corpus facts come from
    # {Query}; URNs resolve through {UrnResolver}.
    class Server
      PROTOCOL_VERSION = "2025-06-18"
      SUPPORTED_PROTOCOL_VERSIONS = %w[
        2024-11-05 2025-03-26 2025-06-18
      ].freeze

      # Protocol-level JSON-RPC failure (invalid request/params, unknown
      # method, unknown resource).
      class RequestError < StandardError
        attr_reader :code

        def initialize(code, message)
          super(message)
          @code = code
        end
      end

      # Tool-level failure: returned as an MCP isError result.
      class ToolError < StandardError; end

      def self.deep_freeze(value)
        case value
        when Hash
          value.each do |key, item|
            deep_freeze(key)
            deep_freeze(item)
          end
        when Array then value.each { |item| deep_freeze(item) }
        end
        value.freeze
      end

      EMPTY_SCHEMA = deep_freeze(
        {
          "type" => "object",
          "properties" => {},
          "additionalProperties" => false,
        },
      )
      STRING_ARG = { "type" => "string" }.freeze
      BOOLEAN_ARG = { "type" => "boolean" }.freeze
      CORPUS_TOOLS = %w[
        list_schemas get_schema get_entity find_usages
      ].freeze

      def self.property_schema(properties, required)
        {
          "type" => "object",
          "properties" => properties,
          "required" => required,
          "additionalProperties" => false,
        }
      end

      TOOLS = deep_freeze(
        [
          {
            "name" => "list_schemas",
            "description" => "List schemas: id, path, element counts, " \
                             "interface targets.",
            "inputSchema" => EMPTY_SCHEMA,
          },
          {
            "name" => "get_schema",
            "description" => "Schema summary: counts, interfaces, " \
                             "dependency closure, dependents.",
            "inputSchema" => property_schema(
              { "schema_id" => STRING_ARG }, ["schema_id"]
            ),
          },
          {
            "name" => "get_entity",
            "description" => "Entity detail: supertypes, subtypes, " \
                             "attributes, where rules, interfaces.",
            "inputSchema" => property_schema(
              { "schema" => STRING_ARG, "entity" => STRING_ARG },
              %w[schema entity],
            ),
          },
          {
            "name" => "find_usages",
            "description" => "Declaration sites referencing a name, " \
                             "grouped by schema and owner.",
            "inputSchema" => property_schema(
              { "name" => STRING_ARG }, ["name"]
            ),
          },
          {
            "name" => "search_elements",
            "description" => "Search declared element names " \
                             "(case-insensitive substring or regex).",
            "inputSchema" => property_schema(
              {
                "pattern" => STRING_ARG,
                "kind" => {
                  "type" => "string",
                  "enum" => Query::SEARCH_KINDS,
                },
                "regex" => BOOLEAN_ARG,
              },
              ["pattern"],
            ),
          },
          {
            "name" => "find_dependents",
            "description" => "Transitive dependents of a schema; " \
                             "include_closure also returns its closure.",
            "inputSchema" => property_schema(
              {
                "schema_id" => STRING_ARG,
                "include_closure" => BOOLEAN_ARG,
              },
              ["schema_id"],
            ),
          },
          {
            "name" => "resolve_urn",
            "description" => "Resolve a URN to its canonical JSON artifact.",
            "inputSchema" => property_schema(
              { "urn" => STRING_ARG }, ["urn"]
            ),
          },
        ],
      )

      # @param manifest_file [String] schema manifest path
      # @param urn [String, nil] corpus URN base
      # @param concepts_dir [String, nil] Glossarist concepts directory
      # @param register_file [String, nil] Glossarist register.yaml
      def initialize(manifest_file:, urn: nil, concepts_dir: nil,
                     register_file: nil)
        @manifest_file = File.expand_path(manifest_file)
        @query = Query.new(manifest_file: @manifest_file, urn: urn)
        @resolver = resolver_for(urn, concepts_dir, register_file)
      end

      # Process one parsed JSON-RPC request or notification.
      #
      # @param request [Hash] parsed JSON-RPC request (string keys)
      # @return [Hash, nil] response, or nil for notifications
      def handle(request)
        return error_response(nil, -32600, "invalid request") unless
          request.is_a?(Hash)

        id = request["id"]
        notification = !request.key?("id")
        body = request_response(id, request["method"], request["params"])
        notification ? nil : body
      rescue RequestError => e
        error_for(id, notification, e.code, e.message)
      rescue StandardError => e
        error_for(id, notification, -32603, "internal error: #{e.message}")
      end

      # Serve newline-delimited JSON-RPC messages until +input+ is
      # exhausted; one response line per request, notifications silent.
      #
      # @param input [IO, StringIO]
      # @param output [IO, StringIO]
      def run(input, output)
        input.each_line do |line|
          next if line.strip.empty?

          response = process_line(line)
          write_response(output, response) if response
        end
      end

      private

      def process_line(line)
        handle(JSON.parse(line))
      rescue JSON::ParserError => e
        error_response(nil, -32700, "parse error: #{e.message}")
      end

      def write_response(output, response)
        output.puts(JSON.generate(CanonicalJson.canonicalize(response)))
        output.flush
      end

      def error_for(id, notification, code, message)
        return nil if notification

        error_response(id, code, message)
      end

      def request_response(id, method, params)
        unless method.is_a?(String)
          raise RequestError.new(-32600,
                                 "invalid request: method must be a string")
        end

        success_response(id, dispatch(method, params))
      end

      def dispatch(method, params)
        validate_params_type!(params)
        dispatch_method(method, params || {})
      end

      def validate_params_type!(params)
        return if params.nil? || params.is_a?(Hash)

        raise RequestError.new(-32602, "params must be an object")
      end

      def dispatch_method(method, params)
        return initialize_result(params) if method == "initialize"
        return nil if method == "notifications/initialized"
        return {} if method == "ping"

        dispatch_capability(method, params)
      end

      def dispatch_capability(method, params)
        case method
        when "tools/list" then { "tools" => TOOLS }
        when "tools/call" then call_tool(params)
        when "resources/list" then { "resources" => resource_definitions }
        when "resources/read" then read_resource(params)
        else raise RequestError.new(-32601, "method not found: #{method}")
        end
      end

      def initialize_result(params)
        {
          "protocolVersion" => negotiated_version(params["protocolVersion"]),
          "capabilities" => { "tools" => {}, "resources" => {} },
          "serverInfo" => { "name" => "suma", "version" => Suma::VERSION },
        }
      end

      def negotiated_version(requested)
        return requested if SUPPORTED_PROTOCOL_VERSIONS.include?(requested)

        PROTOCOL_VERSION
      end

      def call_tool(params)
        name, arguments = tool_call_inputs!(params)
        tool = find_tool!(name)
        validate_tool_arguments!(tool, arguments)
        run_tool(name, arguments)
      end

      def run_tool(name, arguments)
        text_result(invoke_tool(name, arguments))
      rescue Suma::Error, ToolError => e
        error_result(e.message)
      end

      def tool_call_inputs!(params)
        name = params["name"]
        invalid_params!("tools/call requires a string name") unless
          name.is_a?(String)
        arguments = params["arguments"] || {}
        invalid_params!("tools/call arguments must be an object") unless
          arguments.is_a?(Hash)
        [name, arguments]
      end

      def find_tool!(name)
        tool = TOOLS.find { |entry| entry["name"] == name }
        invalid_params!("unknown tool: #{name}") unless tool
        tool
      end

      def validate_tool_arguments!(tool, arguments)
        properties = tool["inputSchema"]["properties"] || {}
        validate_required_arguments!(tool, arguments)
        arguments.each do |key, value|
          property = properties[key]
          invalid_params!("unknown argument: #{key}") unless property
          validate_argument_value!(key, value, property)
        end
      end

      def validate_required_arguments!(tool, arguments)
        Array(tool["inputSchema"]["required"]).each do |key|
          next if arguments.key?(key)

          invalid_params!("missing required argument: #{key}")
        end
      end

      def validate_argument_value!(key, value, property)
        case property["type"]
        when "string"
          invalid_params!("argument #{key} must be a string") unless
            value.is_a?(String)
        when "boolean"
          invalid_params!("argument #{key} must be a boolean") unless
            boolean?(value)
        end
        validate_argument_enum!(key, value, property)
      end

      def boolean?(value)
        [true, false].include?(value)
      end

      def validate_argument_enum!(key, value, property)
        allowed = property["enum"]
        return if allowed.nil? || allowed.include?(value)

        invalid_params!("argument #{key} must be one of: " \
                        "#{allowed.join(', ')}")
      end

      def invoke_tool(name, arguments)
        if CORPUS_TOOLS.include?(name)
          invoke_corpus_tool(name, arguments)
        else
          invoke_extended_tool(name, arguments)
        end
      end

      def invoke_corpus_tool(name, arguments)
        case name
        when "list_schemas" then tool_list_schemas
        when "get_schema" then @query.schema(arguments["schema_id"])
        when "get_entity" then tool_get_entity(arguments)
        when "find_usages" then @query.usages(arguments["name"])
        end
      end

      def invoke_extended_tool(name, arguments)
        case name
        when "search_elements" then tool_search_elements(arguments)
        when "find_dependents" then tool_find_dependents(arguments)
        when "resolve_urn" then tool_resolve_urn(arguments["urn"])
        end
      end

      def tool_list_schemas
        schemas = @query.schema_ids.map do |schema_id|
          schema_summary(@query.schema(schema_id))
        end
        { "schemas" => schemas }
      end

      def schema_summary(payload)
        {
          "id" => payload["id"],
          "path" => payload["source"],
          "counts" => payload["counts"],
          "interfaces" => payload["interfaces"].map do |edge|
            { "kind" => edge["kind"], "target" => edge["target"] }
          end,
        }
      end

      def tool_get_entity(arguments)
        ref = "#{arguments['schema']}.#{arguments['entity']}"
        @query.entity(ref)
      end

      def tool_search_elements(arguments)
        @query.search(
          arguments["pattern"],
          kind: arguments["kind"],
          regex: arguments["regex"] == true,
        )
      end

      def tool_find_dependents(arguments)
        payload = @query.schema(arguments["schema_id"])
        result = {
          "schema" => payload["id"],
          "dependents" => payload["dependents"],
        }
        if arguments["include_closure"] == true
          result["dependency_closure"] = payload["dependency_closure"]
        end
        result
      end

      def tool_resolve_urn(urn)
        unless @resolver
          raise ToolError,
                "resolve_urn requires --urn, --concepts, or --register"
        end

        @resolver.resolve(urn)
      end

      def text_result(payload)
        { "content" => [content_block(CanonicalJson.dump(payload))] }
      end

      def error_result(message)
        {
          "content" => [content_block(message)],
          "isError" => true,
        }
      end

      def content_block(text)
        { "type" => "text", "text" => text }
      end

      def resource_definitions
        @resource_definitions ||= schema_resources + entity_resources
      end

      def schema_resources
        @query.schema_ids.map do |schema_id|
          resource_entry(
            "suma://schema/#{schema_id}",
            schema_id,
            "Schema summary for #{schema_id}",
          )
        end
      end

      def entity_resources
        @query.elements(kind: "entity").map do |entry|
          ref = "#{entry['schema']}.#{entry['element']}"
          resource_entry("suma://entity/#{ref}", ref, "Entity #{ref}")
        end
      end

      def resource_entry(uri, name, description)
        {
          "uri" => uri,
          "name" => name,
          "description" => description,
          "mimeType" => "application/json",
        }
      end

      def read_resource(params)
        uri = params["uri"]
        invalid_params!("resources/read requires a string uri") unless
          uri.is_a?(String)
        { "contents" => [resource_content(uri, resource_payload!(uri))] }
      end

      def resource_content(uri, payload)
        {
          "uri" => uri,
          "mimeType" => "application/json",
          "text" => CanonicalJson.dump(payload),
        }
      end

      def resource_payload!(uri)
        if uri.start_with?("suma://schema/")
          resource_schema_payload(uri.delete_prefix("suma://schema/"))
        elsif uri.start_with?("suma://entity/")
          resource_entity_payload(uri.delete_prefix("suma://entity/"))
        else
          invalid_params!("unsupported resource uri: #{uri}")
        end
      end

      def resource_schema_payload(schema_id)
        invalid_params!("empty schema id in resource uri") if schema_id.empty?
        @query.schema(schema_id)
      rescue Query::NotFoundError => e
        raise RequestError.new(-32002, e.message)
      end

      def resource_entity_payload(ref)
        schema_id, entity_id = ref.split(".", 2)
        if schema_id.to_s.empty? || entity_id.to_s.empty?
          invalid_params!("expected suma://entity/<schema>.<entity>: #{ref}")
        end
        @query.entity("#{schema_id}.#{entity_id}")
      rescue Query::NotFoundError => e
        raise RequestError.new(-32002, e.message)
      end

      def invalid_params!(message)
        raise RequestError.new(-32602, message)
      end

      def success_response(id, result)
        { "jsonrpc" => "2.0", "id" => id, "result" => result }
      end

      def error_response(id, code, message)
        {
          "jsonrpc" => "2.0",
          "id" => id,
          "error" => { "code" => code, "message" => message },
        }
      end

      def resolver_for(urn, concepts_dir, register_file)
        return nil unless urn || concepts_dir || register_file

        UrnResolver.new(
          manifest_file: @manifest_file,
          urn: urn,
          concepts_dir: concepts_dir,
          register_file: register_file,
        )
      end
    end
  end
end
