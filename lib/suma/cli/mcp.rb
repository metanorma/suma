# frozen_string_literal: true

require "thor"

module Suma
  module Cli
    # MCP stdio server command: serves the corpus over newline-delimited
    # JSON-RPC 2.0 (Model Context Protocol). All protocol logic lives in
    # +Suma::Mcp::Server+; this adapter only wires options and stdio.
    class Mcp < Thor
      def self.exit_on_failure?
        true
      end

      desc "mcp", "Serve the schema corpus over MCP (stdio JSON-RPC)"
      option :manifest, type: :string,
                        desc: "Schema manifest YAML (required)"
      option :concepts, type: :string,
                        desc: "Glossarist concepts directory (resolve_urn)"
      option :register, type: :string,
                        desc: "Glossarist register.yaml (dataset URN)"
      option :urn, type: :string, banner: "URN",
                   desc: "Corpus URN base for tech URNs"
      def mcp
        server = Suma::Mcp::Server.new(
          manifest_file: required_manifest!,
          urn: options[:urn],
          concepts_dir: options[:concepts],
          register_file: options[:register],
        )
        server.run($stdin, $stdout)
      end

      private

      def required_manifest!
        manifest = options[:manifest].to_s
        return manifest unless manifest.empty?

        raise Thor::Error, "--manifest SCHEMAS_YAML is required"
      end
    end
  end
end
