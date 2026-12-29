# frozen_string_literal: true

require "spec_helper"
require "json"
require "stringio"
require "suma/cli"
require "suma/cli/mcp"

# CLI wiring: option forwarding, --help, and a real stdio session through
# the executable's command class and the top-level dispatch.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength

RSpec.describe Suma::Cli::Mcp do
  let(:manifest) do
    File.expand_path("../../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:urn_base) { "urn:iso:std:iso:10303:-2:ed-2:en" }

  def run_cli(*args, input: "")
    out = StringIO.new
    err = StringIO.new
    with_streams(StringIO.new(input), out, err) do
      described_class.start(args)
    end
    [out.string, err.string]
  end

  def with_streams(input, out, err)
    saved = [$stdin, $stdout, $stderr, Suma::Utils.output]
    $stdin = input
    $stdout = out
    $stderr = err
    Suma::Utils.output = err
    yield
  ensure
    $stdin = saved[0]
    $stdout = saved[1]
    $stderr = saved[2]
    Suma::Utils.output = saved[3]
  end

  it "serves an MCP stdio session" do
    requests = [
      { "jsonrpc" => "2.0", "id" => 1, "method" => "initialize",
        "params" => { "protocolVersion" => "2025-06-18" } },
      { "jsonrpc" => "2.0", "method" => "notifications/initialized" },
      { "jsonrpc" => "2.0", "id" => 2, "method" => "ping" },
      { "jsonrpc" => "2.0", "id" => 3, "method" => "tools/list" },
      { "jsonrpc" => "2.0", "id" => 4, "method" => "tools/call",
        "params" => { "name" => "get_entity",
                      "arguments" => { "schema" => "gizmo_arm",
                                       "entity" => "gizmo" } } },
    ]
    input = "#{requests.map { |r| JSON.generate(r) }.join("\n")}\n"
    out, err = run_cli("mcp", "--manifest", manifest, "--urn", urn_base,
                       input: input)
    responses = out.lines.map { |line| JSON.parse(line) }

    expect(err).to eq("")
    expect(responses.map { |r| r["id"] }).to eq([1, 2, 3, 4])
    expect(responses[0].dig("result", "serverInfo", "name")).to eq("suma")
    expect(responses[2].dig("result", "tools").length).to eq(7)
    payload = JSON.parse(responses[3].dig("result", "content", 0, "text"))
    expect(payload).to include(
      "kind" => "entity", "schema" => "gizmo_arm", "id" => "gizmo",
    )
  end

  it "is reachable through the top-level CLI" do
    input = "#{JSON.generate('jsonrpc' => '2.0', 'id' => 1,
                             'method' => 'ping')}\n"
    original = ARGV.dup
    out = StringIO.new
    err = StringIO.new
    begin
      ARGV.replace(["mcp", "--manifest", manifest])
      with_streams(StringIO.new(input), out, err) do
        Suma::Cli::Core.start(ARGV.dup)
      end
    ensure
      ARGV.replace(original)
    end

    expect(JSON.parse(out.string)).to include("id" => 1, "result" => {})
  end

  it "requires --manifest with a clear error" do
    expect { described_class.new([], {}).mcp }
      .to raise_error(Thor::Error, /--manifest SCHEMAS_YAML is required/)
  end

  it "documents its options in --help" do
    pattern = Regexp.new([
      "--manifest=MANIFEST.*--concepts=CONCEPTS.*",
      "--register=REGISTER.*--urn=URN",
    ].join, Regexp::MULTILINE)
    expect { Suma::Cli::Core.start(["mcp", "--help"]) }
      .to output(pattern).to_stdout
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength
