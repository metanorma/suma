# frozen_string_literal: true

module Suma
  # S8 Model Context Protocol server: exposes the parsed schema corpus as
  # MCP tools and resources over newline-delimited JSON-RPC 2.0 on stdio.
  module Mcp
    autoload :Server, "suma/mcp/server"
  end
end
