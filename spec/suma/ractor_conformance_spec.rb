# frozen_string_literal: true

require "spec_helper"
require "uuidtools"

# Worker probes for the Ractor conformance suite: a Ractor block may only
# reference constants and its own arguments, so every operation is a Proc
# over shareable inputs, and the expectation is the same Proc run in the
# main Ractor.
module SumaRactorProbes
  CLASSIFICATION = proc do
    [
      Suma::SchemaCategory.find("resources").label,
      Suma::SchemaCategory.for_type(:module_arm).id,
      Suma::SchemaCategory.for_profile(nil).map(&:id),
      Suma::SchemaProfile.fetch("iso10303").classify(id: "x_arm", path: nil),
      Suma::ExpressSchema::Type.classify(id: "ap_gizmo_arm",
                                         path: "applications/ap_gizmo/x.exp"),
    ]
  end

  NAMING = proc do
    [
      Suma::SchemaNaming.display_name("activity_method_assignment_mim"),
      Suma::SchemaNaming.prefixed_name("x_arm", path: "modules/x/arm.exp"),
      Suma::TermClassification.for_schema(id: "x_arm",
                                          path: "modules/x/arm.exp")
        .domain_for("x_arm"),
      Suma::ChangeClassification.classify(action: "added"),
    ]
  end

  IDENTITY = proc do |base|
    [
      Suma::Urn.new(base).for_entity("widget_schema.part"),
      UUIDTools::UUID.sha1_create(Suma::OutputCanonicalizer::NAMESPACE, "seed")
        .to_s,
    ]
  end

  LOGGING = proc do
    Suma::Utils.output = StringIO.new
    Suma::Utils.log("hello from the worker")
    Suma::Utils.output.string
  end

  TOOLCHAIN = proc do
    toolchain = Suma::Provenance.render_toolchain
    [toolchain["suma"], Suma::Provenance.render_toolchain_digest]
  end

  EENGINE = proc { Suma::Eengine::Wrapper.available? }

  POOL = proc { Suma::WorkerPool.new(size: 3).map([1, 2, 3, 4]) { |item| item * 2 } }

  CACHE = proc do |directory|
    cache = Suma::SchemaCache.build(cache_dir: directory)
    cache.store("SCHEMA a;", annotations: false, content: "plain")
    cache.fetch("SCHEMA a;", annotations: false)
  end

  ANCHORS = proc { |directory| Suma::AnchorValidator.new(directory).validate }

  REGISTER = proc do |inputs|
    manifest, base, directory = inputs
    options = { urn: base, id: "reg", ref: "ref" }
    Suma::RegisterManifestGenerator.new(manifest, directory, **options).generate
    Dir.glob(File.join(directory, "**", "*")).map do |f|
      File.read(f) if File.file?(f)
    end
  end

  TEMPLATES = proc do |path|
    [
      Suma::SchemaTemplate::Plain.new("example_schema").rendered_anchors,
      Suma::SchemaTemplate::Plain.new("example_schema").render(path),
      Suma::SchemaTemplate::Document.new("example_schema").render(path),
    ]
  end

  OWL_PROJECTION = proc do |inputs|
    path, base = inputs
    begin
      Suma::OwlProjection.new(path, urn: base)
      "projected"
    rescue Suma::Error => e
      e.message
    end
  end
end

# Ractor conformance (#317): every suma API that does not parse EXPRESS or
# touch the rdf gem runs inside a non-main Ractor exactly as in the main
# Ractor. Two tiers make that true (Suma::Context for per-Ractor state;
# shareable load-time tables elsewhere), and one spawner-side step,
# Suma::RactorSupport.seal! in the main Ractor, covers the Rubies that
# refuse to autoload inside a worker.
#
# Boundaries owned elsewhere, deliberately not exercised here: every
# parse-dependent API (expressir keeps a module-level Config memo and a
# native parser that is not Ractor-safe yet) and the Metanorma compile
# path (metanorma/metanorma#1988).
Suma::RactorSupport.seal!

# One rendered page with a live in-page link, for the anchor validator.
ANCHOR_HTML = '<html><body><a href="#x">y</a><div id="x"></div></body></html>'

RSpec.describe "Ractor conformance", if: RACTOR_WORKERS do
  let(:fixtures) { File.expand_path("../fixtures", __dir__) }
  let(:urn) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:example_schema) { File.join(fixtures, "owl/example_schema.exp") }
  let(:register_inputs) do
    [File.join(fixtures, "extract_terms/schemas-pair.yml"), urn]
  end

  describe "classification and naming" do
    it "reads the category and profile tables like the main Ractor" do
      expect(in_ractor(&SumaRactorProbes::CLASSIFICATION))
        .to eq(SumaRactorProbes::CLASSIFICATION.call)
    end

    it "names and classifies terms identically" do
      expect(in_ractor(&SumaRactorProbes::NAMING)).to eq(SumaRactorProbes::NAMING.call)
    end
  end

  describe "identity" do
    it "composes URNs and deterministic UUIDs identically" do
      expect(in_ractor(urn, &SumaRactorProbes::IDENTITY))
        .to eq(SumaRactorProbes::IDENTITY.call(urn))
    end
  end

  describe "logging" do
    it "writes to the worker's own sink" do
      expect(in_ractor(&SumaRactorProbes::LOGGING))
        .to eq("[suma] hello from the worker\n")
    end
  end

  describe "published process facts" do
    it "reads the render toolchain sealed by the main Ractor" do
      expect(in_ractor(&SumaRactorProbes::TOOLCHAIN))
        .to eq([Suma::VERSION, Suma::Provenance.render_toolchain_digest])
    end
  end

  describe "per-Ractor memos" do
    around do |example|
      previous = ENV.fetch("EENGINE_DISABLED", nil)
      ENV["EENGINE_DISABLED"] = "true"
      example.run
    ensure
      ENV["EENGINE_DISABLED"] = previous
      Suma::Context.reset!(:eengine_path)
    end

    it "answers the eengine probe without touching module state" do
      expect(in_ractor(&SumaRactorProbes::EENGINE)).to be(false)
    end
  end

  describe "parallelism inside a worker" do
    it "runs the thread worker pool" do
      expect(in_ractor(&SumaRactorProbes::POOL)).to eq([2, 4, 6, 8])
    end
  end

  describe "file-backed services" do
    it "stores and fetches through the schema cache" do
      directory = Dir.mktmpdir("suma-ractor-cache-")
      expect(in_ractor(directory, &SumaRactorProbes::CACHE)).to eq("plain")
    end

    it "validates rendered anchors like the main Ractor" do
      directory = Dir.mktmpdir("suma-ractor-anchors-")
      File.write(File.join(directory, "doc_a.html"), ANCHOR_HTML)
      expected = SumaRactorProbes::ANCHORS.call(directory)
      expect(in_ractor(directory, &SumaRactorProbes::ANCHORS)).to eq(expected)
    end

    it "generates the register manifest like the main Ractor" do
      main_dir = Dir.mktmpdir("suma-ractor-register-main-")
      worker_dir = Dir.mktmpdir("suma-ractor-register-worker-")
      expected = SumaRactorProbes::REGISTER.call(register_inputs + [main_dir])
      inputs = register_inputs + [worker_dir]
      expect(in_ractor(inputs, &SumaRactorProbes::REGISTER)).to eq(expected)
    end
  end

  describe "schema templates" do
    it "renders the same anchors and document body as the main Ractor" do
      expected = SumaRactorProbes::TEMPLATES.call(example_schema)
      expect(in_ractor(example_schema,
                       &SumaRactorProbes::TEMPLATES)).to eq(expected)
    end
  end

  describe "main-Ractor-only operations" do
    it "states the OWL projection contract instead of an isolation error" do
      inputs = [File.join(fixtures, "owl/schemas.yaml"), urn]
      message = in_ractor(inputs, &SumaRactorProbes::OWL_PROJECTION)
      expect(message).to include("main Ractor")
    end
  end
end
