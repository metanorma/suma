# frozen_string_literal: true

require "spec_helper"
require "json"
require "stringio"
require "tmpdir"
require "suma/mcp/server"

# Protocol and tool contracts are asserted as whole response envelopes;
# each example pairs a request with its complete JSON-RPC outcome.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Mcp::Server do
  subject(:server) do
    described_class.new(manifest_file: manifest, urn: urn_base)
  end

  let(:manifest) do
    File.expand_path("../../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }

  def request(id, method, params = nil)
    body = { "jsonrpc" => "2.0", "id" => id, "method" => method }
    body["params"] = params unless params.nil?
    server.handle(body)
  end

  def call_tool(name, arguments = {})
    request(1, "tools/call", { "name" => name, "arguments" => arguments })
  end

  def tool_payload(response)
    JSON.parse(response.dig("result", "content", 0, "text"))
  end

  describe "#handle protocol" do
    it "initializes with negotiated protocol version and capabilities" do
      response = request(1, "initialize", {
                           "protocolVersion" => "2025-06-18",
                           "capabilities" => {},
                           "clientInfo" => { "name" => "spec",
                                             "version" => "1" },
                         })

      expect(response).to eq(
        "jsonrpc" => "2.0",
        "id" => 1,
        "result" => {
          "protocolVersion" => "2025-06-18",
          "capabilities" => { "tools" => {}, "resources" => {} },
          "serverInfo" => { "name" => "suma", "version" => Suma::VERSION },
        },
      )
    end

    it "echoes a supported protocol version and falls back otherwise" do
      old = request(1, "initialize", { "protocolVersion" => "2024-11-05" })
      expect(old.dig("result", "protocolVersion")).to eq("2024-11-05")

      unknown = request(2, "initialize", { "protocolVersion" => "1999-01-01" })
      expect(unknown.dig("result", "protocolVersion"))
        .to eq(described_class::PROTOCOL_VERSION)
    end

    it "returns nil for notifications" do
      notification = {
        "jsonrpc" => "2.0", "method" => "notifications/initialized"
      }

      expect(server.handle(notification)).to be_nil
    end

    it "answers ping with an empty result" do
      expect(request(7, "ping")).to eq(
        "jsonrpc" => "2.0", "id" => 7, "result" => {},
      )
    end

    it "lists tools with JSON Schemas" do
      response = request(3, "tools/list")
      tools = response.dig("result", "tools")

      expect(tools.map { |tool| tool["name"] }).to eq(
        %w[
          list_schemas get_schema get_entity find_usages
          search_elements find_dependents resolve_urn
        ],
      )
      tools.each do |tool|
        expect(tool["description"]).to be_a(String)
        expect(tool["description"]).not_to be_empty
        expect(tool["inputSchema"]).to include(
          "type" => "object",
          "additionalProperties" => false,
        )
        expect(tool["inputSchema"]["properties"]).to be_a(Hash)
      end
      entity = tools.find { |tool| tool["name"] == "get_entity" }
      expect(entity["inputSchema"]["required"]).to eq(%w[schema entity])
      search = tools.find { |tool| tool["name"] == "search_elements" }
      expect(search["inputSchema"]["properties"]["kind"]["enum"])
        .to eq(Suma::Query::SEARCH_KINDS)
    end

    it "returns -32601 for an unknown method" do
      response = request(4, "bogus/method")

      expect(response["id"]).to eq(4)
      expect(response["error"]).to include("code" => -32601)
      expect(response["error"]["message"]).to include("bogus/method")
      expect(response).not_to have_key("result")
    end

    it "returns -32600 for invalid requests" do
      expect(server.handle("not a hash")).to include(
        "id" => nil,
        "error" => a_hash_including("code" => -32600),
      )
      missing = server.handle({ "jsonrpc" => "2.0", "id" => 5 })
      expect(missing["id"]).to eq(5)
      expect(missing["error"]).to include("code" => -32600)
    end

    it "returns -32602 for bad params" do
      array_params = request(6, "ping", [])
      expect(array_params["error"]).to include("code" => -32602)

      missing_name = request(7, "tools/call", { "arguments" => {} })
      expect(missing_name["error"]).to include("code" => -32602)

      bad_arguments = request(8, "tools/call", {
                                "name" => "list_schemas",
                                "arguments" => [],
                              })
      expect(bad_arguments["error"]).to include("code" => -32602)

      unknown_tool = request(9, "tools/call", { "name" => "nope" })
      expect(unknown_tool["error"]).to include(
        "code" => -32602,
        "message" => a_string_including("unknown tool: nope"),
      )

      missing_arg = call_tool("get_schema")
      expect(missing_arg["error"]).to include(
        "code" => -32602,
        "message" => a_string_including("missing required argument: schema_id"),
      )

      wrong_type = call_tool("get_schema", { "schema_id" => 12 })
      expect(wrong_type["error"]).to include("code" => -32602)

      unknown_arg = call_tool("get_schema", { "schema_id" => "x", "z" => 1 })
      expect(unknown_arg["error"]).to include(
        "code" => -32602,
        "message" => a_string_including("unknown argument: z"),
      )

      bad_kind = call_tool("search_elements", {
                             "pattern" => "x", "kind" => "bogus"
                           })
      expect(bad_kind["error"]).to include("code" => -32602)
    end
  end

  describe "tools" do
    it "list_schemas returns ids, paths, counts, and interface targets" do
      response = call_tool("list_schemas")
      payload = tool_payload(response)

      expect(response.dig("result", "content", 0, "type")).to eq("text")
      expect(payload["schemas"].map { |s| s["id"] }).to eq(
        %w[ap_gizmo_arm ap_gizmo_mim gizmo_arm widget_schema],
      )
      arm = payload["schemas"].first
      expect(arm).to eq(
        "id" => "ap_gizmo_arm",
        "path" => "schemas/applications/ap_gizmo/ap_gizmo_arm.exp",
        "counts" => { "entity" => 1 },
        "interfaces" => [
          { "kind" => "USE", "target" => "gizmo_arm" },
          { "kind" => "USE", "target" => "widget_schema" },
        ],
      )
    end

    it "get_schema reuses the query schema payload" do
      payload = tool_payload(call_tool("get_schema",
                                       { "schema_id" => "gizmo_arm" }))

      expect(payload).to include(
        "kind" => "schema",
        "id" => "gizmo_arm",
        "dependency_closure" => [],
        "dependents" => ["ap_gizmo_arm", "ap_gizmo_mim"],
      )
      expect(payload["counts"]).to eq(
        "entity" => 2, "enumeration-item" => 3, "type" => 1,
      )
    end

    it "get_entity reuses the query entity payload" do
      payload = tool_payload(call_tool("get_entity", {
                                         "schema" => "gizmo_arm",
                                         "entity" => "calibrated_gizmo",
                                       }))

      expect(payload).to include(
        "kind" => "entity",
        "schema" => "gizmo_arm",
        "id" => "calibrated_gizmo",
        "supertypes" => {
          "direct" => ["gizmo"], "transitive" => ["gizmo"]
        },
      )
      expect(payload["attributes"].map { |a| a["id"] })
        .to eq(["calibration_factor"])
      expect(payload["where_rules"].map { |r| r["id"] })
        .to eq(["sane_factor"])
    end

    it "find_usages groups declaration sites by schema and owner" do
      payload = tool_payload(call_tool("find_usages",
                                       { "name" => "gizmo_state" }))

      expect(payload).to include(
        "kind" => "usages", "name" => "gizmo_state", "total" => 2,
      )
      expect(payload["schemas"].map { |s| s["schema"] })
        .to eq(%w[ap_gizmo_arm gizmo_arm])
    end

    it "search_elements supports substring and regex matching" do
      substring = tool_payload(call_tool("search_elements", {
                                           "pattern" => "gizmo",
                                           "kind" => "entity",
                                         }))
      expect(substring["total"]).to eq(4)

      regex = tool_payload(call_tool("search_elements", {
                                       "pattern" => "^GIZMO$",
                                       "regex" => true,
                                       "kind" => "entity",
                                     }))
      expect(regex["matches"].map { |m| m["element"] }).to eq(["gizmo"])
    end

    it "find_dependents returns dependents and optionally the closure" do
      basic = tool_payload(call_tool("find_dependents", {
                                       "schema_id" => "ap_gizmo_arm",
                                     }))
      expect(basic).to eq(
        "schema" => "ap_gizmo_arm",
        "dependents" => ["ap_gizmo_mim"],
      )

      full = tool_payload(call_tool("find_dependents", {
                                      "schema_id" => "ap_gizmo_arm",
                                      "include_closure" => true,
                                    }))
      expect(full).to eq(
        "schema" => "ap_gizmo_arm",
        "dependents" => ["ap_gizmo_mim"],
        "dependency_closure" => ["gizmo_arm", "widget_schema"],
      )
    end

    it "resolve_urn resolves tech URNs through UrnResolver" do
      urn = "#{urn_base}:tech:gizmo_arm.gizmo"
      payload = tool_payload(call_tool("resolve_urn", { "urn" => urn }))

      expect(payload).to include(
        "kind" => "entity",
        "schema" => "gizmo_arm",
        "id" => "gizmo",
        "urn" => "#{urn_base}:tech:gizmo_arm.gizmo",
      )
    end

    it "resolve_urn resolves concepts and datasets from flags" do
      Dir.mktmpdir("suma_mcp_concepts") do |concepts_dir|
        Dir.mktmpdir("suma_mcp_register") do |register_dir|
          Suma::TermExtractor.new(manifest, concepts_dir, urn: urn_base).call
          Suma::RegisterManifestGenerator.new(
            manifest, register_dir,
            urn: "#{urn_base}:tech:*",
            id: "iso10303-2-express",
            ref: "ISO 10303-2 EXPRESS Concepts"
          ).generate
          configured = described_class.new(
            manifest_file: manifest,
            urn: urn_base,
            concepts_dir: concepts_dir,
            register_file: File.join(register_dir, "register.yaml"),
          )
          concept_urn = "#{urn_base}:term:widget_schema.widget"
          concept = configured.handle(
            "jsonrpc" => "2.0", "id" => 1, "method" => "tools/call",
            "params" => {
              "name" => "resolve_urn",
              "arguments" => { "urn" => concept_urn },
            }
          )
          dataset = configured.handle(
            "jsonrpc" => "2.0", "id" => 2, "method" => "tools/call",
            "params" => {
              "name" => "resolve_urn",
              "arguments" => { "urn" => "#{urn_base}:tech" },
            }
          )

          expect(tool_payload(concept)["kind"]).to eq("concept")
          expect(tool_payload(dataset)["kind"]).to eq("dataset")
        end
      end
    end
  end

  describe "tool errors and determinism" do
    it "returns tool-level isError results for domain failures" do
      missing = call_tool("get_entity", {
                            "schema" => "gizmo_arm", "entity" => "nope"
                          })
      expect(missing).not_to have_key("error")
      expect(missing.dig("result", "isError")).to be(true)
      expect(missing.dig("result", "content", 0, "text"))
        .to include("entity not found: gizmo_arm.nope")

      unknown_usage = call_tool("find_usages", { "name" => "nope" })
      expect(unknown_usage.dig("result", "isError")).to be(true)

      bad_regex = call_tool("search_elements", {
                              "pattern" => "[", "regex" => true
                            })
      expect(bad_regex.dig("result", "isError")).to be(true)
      expect(bad_regex.dig("result", "content", 0, "text"))
        .to include("invalid regular expression")

      unknown_urn = call_tool("resolve_urn", {
                                "urn" => "#{urn_base}:tech:nope.missing",
                              })
      expect(unknown_urn.dig("result", "isError")).to be(true)
      expect(unknown_urn.dig("result", "content", 0, "text"))
        .to include("urn does not resolve")

      unconfigured = described_class.new(manifest_file: manifest)
      response = unconfigured.handle(
        "jsonrpc" => "2.0", "id" => 1, "method" => "tools/call",
        "params" => { "name" => "resolve_urn", "arguments" => { "urn" => "x" } }
      )
      expect(response.dig("result", "isError")).to be(true)
      expect(response.dig("result", "content", 0, "text"))
        .to include("requires --urn")
    end

    it "returns identical canonical JSON text across calls" do
      first = call_tool("list_schemas")
      second = call_tool("list_schemas")

      expect(first.dig("result", "content", 0, "text"))
        .to eq(second.dig("result", "content", 0, "text"))
      payload = JSON.parse(first.dig("result", "content", 0, "text"))
      expect(payload.keys).to eq(payload.keys.sort)
    end
  end

  describe "resources" do
    it "lists schema and entity resources" do
      response = request(10, "resources/list")
      resources = response.dig("result", "resources")

      expect(resources.length).to eq(9)
      expect(resources.first).to eq(
        "uri" => "suma://schema/ap_gizmo_arm",
        "name" => "ap_gizmo_arm",
        "description" => "Schema summary for ap_gizmo_arm",
        "mimeType" => "application/json",
      )
      expect(resources.map { |r| r["uri"] }).to include(
        "suma://schema/widget_schema",
        "suma://entity/gizmo_arm.calibrated_gizmo",
        "suma://entity/ap_gizmo_mim.ap_gizmo_mapping",
      )
    end

    it "reads schema and entity resources as canonical JSON" do
      schema = request(11, "resources/read", {
                         "uri" => "suma://schema/ap_gizmo_arm",
                       })
      entity = request(12, "resources/read", {
                         "uri" => "suma://entity/gizmo_arm.calibrated_gizmo",
                       })

      contents = schema.dig("result", "contents")
      expect(contents.length).to eq(1)
      expect(contents.first).to include(
        "uri" => "suma://schema/ap_gizmo_arm",
        "mimeType" => "application/json",
      )
      schema_payload = JSON.parse(contents.first["text"])
      expect(schema_payload).to include(
        "kind" => "schema", "id" => "ap_gizmo_arm",
        "dependents" => ["ap_gizmo_mim"]
      )
      entity_payload = JSON.parse(entity.dig("result", "contents", 0, "text"))
      expect(entity_payload).to include(
        "kind" => "entity", "id" => "calibrated_gizmo",
      )
      expect(contents.first["text"])
        .to eq(tool_payload(call_tool("get_schema",
                                      { "schema_id" => "ap_gizmo_arm" }))
          .then { |payload| Suma::CanonicalJson.dump(payload) })
    end

    it "returns protocol errors for bad or missing resources" do
      unknown_schema = request(13, "resources/read", {
                                 "uri" => "suma://schema/nope",
                               })
      expect(unknown_schema["error"]).to include("code" => -32002)

      unknown_entity = request(14, "resources/read", {
                                 "uri" => "suma://entity/gizmo_arm.nope",
                               })
      expect(unknown_entity["error"]).to include("code" => -32002)

      bad_scheme = request(15, "resources/read", {
                             "uri" => "http://example.org/x",
                           })
      expect(bad_scheme["error"]).to include("code" => -32602)

      malformed = request(16, "resources/read", {
                            "uri" => "suma://entity/gizmo_arm",
                          })
      expect(malformed["error"]).to include("code" => -32602)

      missing_uri = request(17, "resources/read", {})
      expect(missing_uri["error"]).to include("code" => -32602)
    end
  end

  describe "#run" do
    it "drives a full session over newline-delimited JSON-RPC pipes" do
      messages = [
        { "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
          "params" => { "protocolVersion" => "2025-06-18" } },
        { "jsonrpc" => "2.0", "method" => "notifications/initialized" },
        { "jsonrpc" => "2.0", "id" => 2, "method" => "ping" },
        { "jsonrpc" => "2.0", "id" => 3, "method" => "tools/list" },
        { "jsonrpc" => "2.0", "id" => 4, "method" => "tools/call",
          "params" => { "name" => "list_schemas", "arguments" => {} } },
        { "jsonrpc" => "2.0", "id" => 5, "method" => "tools/call",
          "params" => {
            "name" => "get_schema",
            "arguments" => { "schema_id" => "gizmo_arm" },
          } },
        { "jsonrpc" => "2.0", "id" => 6, "method" => "tools/call",
          "params" => {
            "name" => "get_entity",
            "arguments" => { "schema" => "gizmo_arm",
                             "entity" => "calibrated_gizmo" },
          } },
        { "jsonrpc" => "2.0", "id" => 7, "method" => "tools/call",
          "params" => {
            "name" => "find_usages", "arguments" => { "name" => "gizmo_state" }
          } },
        { "jsonrpc" => "2.0", "id" => 8, "method" => "tools/call",
          "params" => {
            "name" => "search_elements",
            "arguments" => { "pattern" => "gizmo", "kind" => "entity" },
          } },
        { "jsonrpc" => "2.0", "id" => 9, "method" => "tools/call",
          "params" => {
            "name" => "find_dependents",
            "arguments" => { "schema_id" => "ap_gizmo_arm",
                             "include_closure" => true },
          } },
        { "jsonrpc" => "2.0", "id" => 10, "method" => "tools/call",
          "params" => {
            "name" => "resolve_urn",
            "arguments" => { "urn" => "#{urn_base}:tech:gizmo_arm.gizmo" },
          } },
        { "jsonrpc" => "2.0", "id" => 11, "method" => "resources/list" },
        { "jsonrpc" => "2.0", "id" => 12, "method" => "resources/read",
          "params" => { "uri" => "suma://schema/ap_gizmo_arm" } },
        { "jsonrpc" => "2.0", "id" => 13, "method" => "resources/read",
          "params" => {
            "uri" => "suma://entity/gizmo_arm.calibrated_gizmo",
          } },
      ]
      input = StringIO.new(
        "#{messages.map { |message| JSON.generate(message) }.join("\n")}\n" \
        "\nnot json\n",
      )
      output = StringIO.new

      server.run(input, output)
      responses = output.string.lines.map { |line| JSON.parse(line) }

      expect(responses.length).to eq(messages.length)
      expect(responses.map { |r| r["jsonrpc"] }).to all(eq("2.0"))
      expect(responses.last).to include(
        "id" => nil,
        "error" => a_hash_including("code" => -32700),
      )
      by_id = responses.reject { |r| r["id"].nil? }
        .to_h { |r| [r["id"], r] }
      expect(by_id.keys).to eq([1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13])
      expect(by_id[1].dig("result", "protocolVersion")).to eq("2025-06-18")
      expect(by_id[3].dig("result", "tools").length).to eq(7)
      expect(tool_payload(by_id[4])["schemas"].length).to eq(4)
      expect(tool_payload(by_id[5])["id"]).to eq("gizmo_arm")
      expect(tool_payload(by_id[6])["id"]).to eq("calibrated_gizmo")
      expect(tool_payload(by_id[7])["total"]).to eq(2)
      expect(tool_payload(by_id[8])["total"]).to eq(4)
      expect(tool_payload(by_id[9])).to eq(
        "schema" => "ap_gizmo_arm",
        "dependents" => ["ap_gizmo_mim"],
        "dependency_closure" => ["gizmo_arm", "widget_schema"],
      )
      expect(tool_payload(by_id[10])["id"]).to eq("gizmo")
      expect(by_id[11].dig("result", "resources").length).to eq(9)
      expect(JSON.parse(by_id[12].dig("result", "contents", 0, "text"))["id"])
        .to eq("ap_gizmo_arm")
      expect(JSON.parse(by_id[13].dig("result", "contents", 0, "text"))["id"])
        .to eq("calibrated_gizmo")
    end

    it "emits no output for notifications and skips blank lines" do
      input = StringIO.new(
        "\n" \
        "#{JSON.generate('jsonrpc' => '2.0',
                         'method' => 'notifications/initialized')}\n" \
        "\n",
      )
      output = StringIO.new

      server.run(input, output)

      expect(output.string).to eq("")
    end
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
