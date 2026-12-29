# frozen_string_literal: true

require "spec_helper"
require "json"
require "stringio"
require "tmpdir"
require "suma/cli/validate"
require "suma/cli/delivery"
require "suma/diagnostics/sarif"

# End-to-end --sarif wiring for every validation gate: file output,
# stdout ("-"), closure's --format sarif, failing and passing runs.
# rubocop:disable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/DescribeClass

RSpec.describe "CLI SARIF output" do
  let(:closure_good) do
    File.expand_path("../../fixtures/ap_publication/schemas.yaml", __dir__)
  end
  let(:closure_broken) do
    File.expand_path("../../fixtures/closure/schemas.yaml", __dir__)
  end
  let(:link_schemas) do
    File.expand_path("../../fixtures/link_validation/schemas.yml", __dir__)
  end

  def parse_sarif(text)
    JSON.parse(text)
  end

  def sarif_results_from(path)
    parse_sarif(File.read(path)).fetch("runs").first.fetch("results")
  end

  def capture_stdout
    out = StringIO.new
    saved = $stdout
    $stdout = out
    yield
    out.string
  ensure
    $stdout = saved
  end

  def write(path, content)
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, content)
  end

  describe "validate closure" do
    it "writes SARIF for a failing corpus and stays a gate" do
      sarif = File.join(Dir.mktmpdir("suma_sarif_closure"), "out.sarif")
      cli = Suma::Cli::Validate.new([], { "sarif" => sarif })

      expect { cli.closure(closure_broken) }
        .to raise_error(Thor::Error, /Referential closure failed/)
      results = sarif_results_from(sarif)
      expect(results.length).to eq(5)
      expect(results.map { |r| r["ruleId"] }.uniq)
        .to eq(["SUMA_CLOSURE_UNRESOLVED"])
      first = results.first
      expect(first.dig("locations", 0, "physicalLocation",
                       "artifactLocation", "uri"))
        .to eq("spec/fixtures/closure/broken.exp")
      expect(first.dig("locations", 0, "physicalLocation", "region",
                       "startLine")).to be_a(Integer)
      expect(first.dig("properties", "fullDescription")).to be_a(String)
    end

    it "writes a zero-result SARIF log for a passing corpus" do
      sarif = File.join(Dir.mktmpdir("suma_sarif_closure"), "out.sarif")
      cli = Suma::Cli::Validate.new([], { "sarif" => sarif })

      cli.closure(closure_good)

      expect(sarif_results_from(sarif)).to eq([])
      log = parse_sarif(File.read(sarif))
      expect(log["version"]).to eq("2.1.0")
      expect(log.dig("runs", 0, "tool", "driver", "rules")).not_to be_empty
    end

    it "supports --format sarif on stdout" do
      cli = Suma::Cli::Validate.new([], { "format" => "sarif" })
      text = capture_stdout { cli.closure(closure_good) }
      log = parse_sarif(text)

      expect(log["version"]).to eq("2.1.0")
      expect(log.dig("runs", 0, "results")).to eq([])

      broken_cli = Suma::Cli::Validate.new([], { "format" => "sarif" })
      failed = capture_stdout do
        expect { broken_cli.closure(closure_broken) }
          .to raise_error(Thor::Error)
      end
      expect(parse_sarif(failed).dig("runs", 0, "results").length).to eq(5)
    end

    it "supports --sarif - without mixing human output" do
      cli = Suma::Cli::Validate.new([], { "sarif" => "-" })
      text = capture_stdout do
        expect { cli.closure(closure_broken) }
          .to raise_error(Thor::Error)
      end

      expect(parse_sarif(text).dig("runs", 0, "results").length).to eq(5)
    end
  end

  describe "validate links" do
    it "writes SARIF for unresolved links and supports stdout" do
      dir = Dir.mktmpdir("suma_sarif_links")
      docs = File.join(dir, "documents")
      FileUtils.mkdir_p(docs)
      File.write(File.join(docs, "bad.adoc"),
                 "intro\n<<express:missing_schema>>\n")
      sarif = File.join(dir, "links.sarif")
      cli = Suma::Cli::Validate.new([], { "sarif" => sarif })

      cli.links(link_schemas, docs, File.join(dir, "summary.txt"))

      results = sarif_results_from(sarif)
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("SUMA_LINK_UNRESOLVED")
      expect(results.first["message"]["text"]).to include("missing_schema")
      expect(results.first.dig("locations", 0, "physicalLocation",
                               "region", "startLine")).to eq(2)
      expect(results.first.dig("locations", 0, "physicalLocation",
                               "artifactLocation", "uri"))
        .to end_with("documents/bad.adoc")

      stdout_cli = Suma::Cli::Validate.new([], { "sarif" => "-" })
      text = capture_stdout do
        stdout_cli.links(link_schemas, docs, nil)
      end
      expect(parse_sarif(text).dig("runs", 0, "results").length).to eq(1)
    end
  end

  describe "validate anchors" do
    it "writes SARIF for dead anchors and supports stdout" do
      dir = Dir.mktmpdir("suma_sarif_anchors")
      write(File.join(dir, "dead", "doc_dead.adoc"),
            "See <<dead.missing,missing>>.\n")
      write(File.join(dir, "dead", "doc_dead.html"),
            "<h2 id=\"dead\">dead</h2>\n")
      sarif = File.join(dir, "anchors.sarif")
      cli = Suma::Cli::Validate.new([], { "sarif" => sarif })

      expect { cli.anchors(dir) }
        .to raise_error(Thor::Error, /Anchor validation failed/)
      results = sarif_results_from(sarif)
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("SUMA_ANCHOR_DEAD")
      expect(results.first["message"]["text"]).to include("dead.missing")
      expect(results.first.dig("locations", 0, "physicalLocation",
                               "artifactLocation", "uri"))
        .to end_with("doc_dead.adoc")
      expect(results.first.dig("locations", 0, "physicalLocation"))
        .not_to have_key("region")

      ok_dir = Dir.mktmpdir("suma_sarif_anchors_ok")
      write(File.join(ok_dir, "ok", "doc_ok.adoc"), "== ok\n")
      write(File.join(ok_dir, "ok", "doc_ok.html"),
            "<h2 id=\"ok\">ok</h2>\n")
      ok_sarif = File.join(ok_dir, "anchors.sarif")
      Suma::Cli::Validate.new([], { "sarif" => ok_sarif }).anchors(ok_dir)
      expect(sarif_results_from(ok_sarif)).to eq([])

      stdout_cli = Suma::Cli::Validate.new([], { "sarif" => "-" })
      text = capture_stdout do
        expect { stdout_cli.anchors(dir) }.to raise_error(Thor::Error)
      end
      expect(parse_sarif(text).dig("runs", 0, "results", 0, "ruleId"))
        .to eq("SUMA_ANCHOR_DEAD")
    end
  end

  describe "validate svgmap" do
    def svgmap_fixture(root)
      write(File.join(root, "schemas/demo_schema.exp"), <<~EXP)
        (*"demo_schema.__expressg"
        [[demo_schema_expg1]]
        [.svgmap]
        ====
        image::demo.expg1.svg[]

        * <<express:alpha_schema>>; 1
        * <<express:demo_schema>>; 2
        ====

        *)
        SCHEMA demo_schema;
        END_SCHEMA;
      EXP
      write(File.join(root, "schemas/demo.expg1.svg"), <<~SVG)
        <svg xmlns="http://www.w3.org/2000/svg">
        <a href="1"><rect/></a>
        <a href="2"><rect/></a>
        <a href="3"><rect/></a>
        </svg>
      SVG
      manifest = File.join(root, "schemas.yaml")
      File.write(manifest, "schemas:\n  demo_schema:\n    path: " \
                           "schemas/demo_schema.exp\n")
      manifest
    end

    it "writes SARIF for fresh violations and zero on a passing run" do
      dir = Dir.mktmpdir("suma_sarif_svgmap")
      manifest = svgmap_fixture(dir)
      baseline = File.join(dir, "svgmap-baseline.yml")
      expect do
        Suma::Cli::Validate.new([], { "write_baseline" => true })
          .svgmap(manifest)
      end.to output(/svgmap baseline written/).to_stdout

      write(File.join(dir, "schemas/demo.expg1.svg"), <<~SVG)
        <svg xmlns="http://www.w3.org/2000/svg">
        <a href="1"><rect/></a>
        <a href="2"><rect/></a>
        <a href="3"><rect/></a>
        <a href="4"><rect/></a>
        </svg>
      SVG
      sarif = File.join(dir, "svgmap.sarif")
      cli = Suma::Cli::Validate.new([], {
                                      "sarif" => sarif,
                                      "baseline" => baseline,
                                    })
      expect { cli.svgmap(manifest) }
        .to raise_error(Thor::Error, /new svgmap violation/)
      results = sarif_results_from(sarif)
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("SUMA_SVGMAP_UNLISTED_SHAPE")
      expect(results.first["message"]["text"]).to include("4")
      expect(results.first.dig("locations", 0, "physicalLocation",
                               "artifactLocation", "uri"))
        .to end_with("schemas/demo_schema.exp")

      passing_sarif = File.join(dir, "passing.sarif")
      write(File.join(dir, "schemas/demo.expg1.svg"), <<~SVG)
        <svg xmlns="http://www.w3.org/2000/svg">
        <a href="1"><rect/></a>
        <a href="2"><rect/></a>
        </svg>
      SVG
      passing = Suma::Cli::Validate.new([], {
                                          "sarif" => passing_sarif,
                                          "baseline" => baseline,
                                        })
      expect { passing.svgmap(manifest) }.not_to raise_error
      expect(sarif_results_from(passing_sarif)).to eq([])
    end
  end

  describe "validate mappings" do
    def mapping_support?
      require "expressir/mapping"
      true
    rescue LoadError, NameError
      false
    end

    def ghost_mapping(ghost)
      <<~YAML
        ---
        ae:
        - entity: <<express:#{ghost}.thing,thing>>
          aimelt: <<express:m_arm.thing,thing>>
        sc: []
      YAML
    end

    it "writes SARIF for new drift and zero for a passing run" do
      skip "requires expressir >= 2.4.20 (Expressir::Mapping)" unless
        mapping_support?

      dir = Dir.mktmpdir("suma_sarif_mappings")
      documents = File.join(dir, "documents")
      module_dir = File.join(documents, "modules", "m")
      mapping_path = File.join(module_dir, "mapping.yaml")
      baseline = File.join(documents, "mapping-drift-baseline.yml")
      write(File.join(module_dir, "arm.exp"),
            "SCHEMA m_arm;\n" \
            "ENTITY thing; a : STRING; END_ENTITY;\nEND_SCHEMA;\n")
      write(mapping_path, ghost_mapping("ghost"))

      expect do
        Suma::Cli::Validate.new([], { "write_baseline" => true })
          .mappings(documents)
      end.to output(/baseline written/).to_stdout

      passing_sarif = File.join(dir, "passing.sarif")
      passing = Suma::Cli::Validate.new([], {
                                          "sarif" => passing_sarif,
                                          "baseline" => baseline,
                                        })
      expect { passing.mappings(documents) }
        .to output(/0 new/).to_stdout
      expect(sarif_results_from(passing_sarif)).to eq([])

      write(mapping_path, ghost_mapping("new_ghost"))
      sarif = File.join(dir, "mappings.sarif")
      cli = Suma::Cli::Validate.new([], {
                                      "sarif" => sarif,
                                      "baseline" => baseline,
                                    })
      expect { cli.mappings(documents) }
        .to raise_error(Thor::Error, /new mapping drift/)
      results = sarif_results_from(sarif)
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("SUMA_MAPPING_DRIFT")
      expect(results.first["message"]["text"]).to include("unknown_link")
      expect(results.first["message"]["text"]).to include("new_ghost")
      expect(results.first.dig("locations", 0, "physicalLocation",
                               "artifactLocation", "uri"))
        .to end_with("modules/m/mapping.yaml")
    end
  end

  describe "delivery verify" do
    def build_broken_site(root)
      write(File.join(root, "a.html"),
            '<html><body><a href="missing.html">m</a></body></html>')
      write(File.join(root, "b.html"),
            "<html><body>nothing links here</body></html>")
    end

    def build_clean_site(root)
      write(File.join(root, "a.html"),
            '<html><body><a href="b.html#x">b</a></body></html>')
      write(File.join(root, "b.html"),
            '<html><body><h1 id="x">X</h1></body></html>')
    end

    it "writes SARIF for broken links and zero for a clean site" do
      dir = Dir.mktmpdir("suma_sarif_delivery")
      build_broken_site(dir)
      sarif = File.join(dir, "delivery.sarif")
      cli = Suma::Cli::Delivery.new([], { "sarif" => sarif })

      expect { cli.verify(dir) }
        .to raise_error(RuntimeError, /broken links found \(1\)/)
      results = sarif_results_from(sarif)
      expect(results.length).to eq(1)
      expect(results.first["ruleId"]).to eq("SUMA_DELIVERY_BROKEN_LINK")
      expect(results.first["message"]["text"]).to include("missing.html")
      expect(results.first.dig("locations", 0, "physicalLocation",
                               "artifactLocation", "uri"))
        .to end_with("a.html")

      clean = Dir.mktmpdir("suma_sarif_delivery_clean")
      build_clean_site(clean)
      clean_sarif = File.join(clean, "delivery.sarif")
      expect do
        Suma::Cli::Delivery.new([], { "sarif" => clean_sarif }).verify(clean)
      end.not_to raise_error
      expect(sarif_results_from(clean_sarif)).to eq([])

      stdout_cli = Suma::Cli::Delivery.new([], { "sarif" => "-" })
      text = capture_stdout do
        expect { stdout_cli.verify(dir) }.to raise_error(RuntimeError)
      end
      expect(parse_sarif(text).dig("runs", 0, "results", 0, "ruleId"))
        .to eq("SUMA_DELIVERY_BROKEN_LINK")
    end
  end
end

# rubocop:enable RSpec/MultipleExpectations, RSpec/ExampleLength, RSpec/DescribeClass
