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
    projection = Suma::OwlProjection.new(path, urn: base)
    [projection.graph.triples.size, projection.to_turtle, projection.validate]
  end

  EXPRESS_PARSE = proc do |inputs|
    path, directory = inputs
    schema = Suma::ExpressSchema.new(id: "x", path: path,
                                     output_path: directory)
    [schema.parsed.schemas.first.id, schema.to_plain.lines.first.to_s.strip]
  end

  CORPUS_GRAPH = proc do |manifest|
    graph = Suma::CorpusGraph.from_manifest(manifest)
    [graph.schema_ids.sort, graph.dependents_of("gizmo_arm").sort]
  end

  CLOSURE = proc do |manifest|
    graph = Suma::CorpusGraph.from_manifest(manifest)
    Suma::ClosureValidator.new(graph).validate_manifest(manifest).map(&:to_h)
  end

  COLLECTION_GRAPH = proc do |inputs|
    manifest, base = inputs
    document = Suma::CollectionGraph.from_manifest(manifest, urn: base)
    derived = Suma::CollectionGraph.derive(document, urn: base)
    [document.nodes.size, derived.nodes.size,
     document.validate(attach: true).class.name]
  end

  LINKS = proc do |path|
    repository = Expressir::Express::Parser.from_file(path)
    index = Suma::SchemaIndex.new(repository)
    links = { path => ["example_schema.part"] }
    unresolved = Suma::LinkValidator.new(index).validate(links)
    result = Suma::LinkValidation::Result.new(adoc_count: 0, exp_count: 1,
                                              total_links: 1,
                                              unresolved: unresolved)
    [unresolved.map(&:to_h), Suma::LinkValidation.generate_summary(result)]
  end

  TERMS = proc do |inputs|
    manifest, base, directory = inputs
    Suma::TermExtractor.new(manifest, directory, urn: base).call
    Dir.children(directory).sort
  end

  EXPORT = proc do |inputs|
    manifest, directory = inputs
    entries = Expressir::SchemaManifest.from_file(manifest).schemas
    schemas = entries.map do |entry|
      category = Suma::SchemaCategory.for_schema(id: entry.id, path: entry.path)
      output_path = File.join(directory, category.directory)
      Suma::ExpressSchema.new(id: entry.id, path: entry.path.to_s,
                              output_path: output_path)
    end
    Suma::SchemaExporter.new(schemas: schemas, output_path: directory,
                             options: { jobs: 2 }).export
    Dir.glob(File.join(directory, "**", "*.exp")).map { |f| File.size(f) }.sort
  end

  GCR = proc do |inputs|
    manifest, base, directory = inputs
    concepts = File.join(directory, "concepts")
    register = File.join(directory, "register.yaml")
    Suma::TermExtractor.new(manifest, concepts, urn: base).call
    options = { urn: base, id: "reg", ref: "ref" }
    Suma::RegisterManifestGenerator.new(manifest, directory, **options).generate
    package = File.join(directory, "gcr")
    Suma::GcrPackage.new(concepts_dir: concepts, register_file: register,
                         shortname: "x", version: "1",
                         title: "T", description: "D").write(package)
    Dir.children(package).sort
  end

  RESOLVE = proc do |inputs|
    manifest, base, directory = inputs
    concepts = File.join(directory, "concepts")
    register = File.join(directory, "register.yaml")
    Suma::TermExtractor.new(manifest, concepts, urn: base).call
    options = { urn: base, id: "reg", ref: "ref" }
    Suma::RegisterManifestGenerator.new(manifest, directory, **options).generate
    options = { manifest_file: manifest, urn: base, concepts_dir: concepts,
                register_file: register }
    resolver = Suma::UrnResolver.new(**options)
    urn = "#{base}:tech:Pair_arm.paired_thing"
    [resolver.resolve(urn).class.name, resolver.artifacts.size]
  end
end

# Ractor conformance (#317): every suma API runs inside a non-main Ractor
# exactly as in the main Ractor. Two tiers make that true (Suma::Context
# for per-Ractor state; shareable load-time tables elsewhere), the
# third-party state the API touches is sealed (Suma::RdfSeal for the rdf
# gem; Expressir.warm_for_ractors! for the parser), and one spawner-side
# step, Suma::RactorSupport.seal! in the main Ractor, covers the Rubies
# that refuse to autoload inside a worker.
#
# The parse-dependent APIs additionally need the Ractor-safe expressir
# line (lutaml/expressir#924): those examples run when the installed
# expressir provides warm_for_ractors! and are skipped on an older release.
#
# The Metanorma compile path (SchemaCompiler) stays main-Ractor-only until
# metanorma/metanorma#1988 lands.
Suma::RactorSupport.seal!

EXPRESSIR_RACTOR_READY = Expressir.respond_to?(:warm_for_ractors!)

# One rendered page with a live in-page link, for the anchor validator.
ANCHOR_HTML = '<html><body><a href="#x">y</a><div id="x"></div></body></html>'

RSpec.describe "Ractor conformance", if: RACTOR_WORKERS do
  let(:fixtures) { File.expand_path("../fixtures", __dir__) }
  let(:urn) { "urn:iso:std:iso:10303:-2:ed-2:en" }
  let(:example_schema) { File.join(fixtures, "owl/example_schema.exp") }
  let(:owl_manifest) { File.join(fixtures, "owl/schemas.yaml") }
  let(:closure_manifest) { File.join(fixtures, "closure/schemas.yaml") }
  let(:collection_manifest) do
    File.join(fixtures, "collection_graph/schemas.yaml")
  end
  let(:export_manifest) { File.join(fixtures, "export/schemas-test.yml") }
  let(:terms_manifest) { File.join(fixtures, "extract_terms/schemas-pair.yml") }
  let(:register_inputs) { [terms_manifest, urn] }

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

  describe "OWL projection over the sealed rdf gem" do
    it "projects the same graph, Turtle and validation as the main Ractor",
       if: EXPRESSIR_RACTOR_READY do
      expected = SumaRactorProbes::OWL_PROJECTION.call([owl_manifest, urn])
      expect(in_ractor([owl_manifest, urn], &SumaRactorProbes::OWL_PROJECTION))
        .to eq(expected)
    end
  end

  describe "EXPRESS parsing and the corpus graph",
           if: EXPRESSIR_RACTOR_READY do
    it "parses and reformats a schema like the main Ractor" do
      main_dir = Dir.mktmpdir("suma-ractor-parse-main-")
      worker_dir = Dir.mktmpdir("suma-ractor-parse-worker-")
      expected = SumaRactorProbes::EXPRESS_PARSE.call([example_schema,
                                                       main_dir])
      expect(in_ractor([example_schema, worker_dir],
                       &SumaRactorProbes::EXPRESS_PARSE)).to eq(expected)
    end

    it "builds the corpus graph and dependents identically" do
      expected = SumaRactorProbes::CORPUS_GRAPH.call(closure_manifest)
      expect(in_ractor(closure_manifest, &SumaRactorProbes::CORPUS_GRAPH))
        .to eq(expected)
    end

    it "validates referential closure identically" do
      expected = SumaRactorProbes::CLOSURE.call(closure_manifest)
      expect(in_ractor(closure_manifest,
                       &SumaRactorProbes::CLOSURE)).to eq(expected)
    end

    it "builds and validates the collection graph identically" do
      inputs = [collection_manifest, urn]
      expected = SumaRactorProbes::COLLECTION_GRAPH.call(inputs)
      expect(in_ractor(inputs,
                       &SumaRactorProbes::COLLECTION_GRAPH)).to eq(expected)
    end

    it "validates cross-reference links identically" do
      expected = SumaRactorProbes::LINKS.call(example_schema)
      expect(in_ractor(example_schema,
                       &SumaRactorProbes::LINKS)).to eq(expected)
    end
  end

  describe "corpus services", if: EXPRESSIR_RACTOR_READY do
    it "extracts terms identically" do
      main_dir = Dir.mktmpdir("suma-ractor-terms-main-")
      worker_dir = Dir.mktmpdir("suma-ractor-terms-worker-")
      expected = SumaRactorProbes::TERMS.call(register_inputs + [main_dir])
      expect(in_ractor(register_inputs + [worker_dir],
                       &SumaRactorProbes::TERMS)).to eq(expected)
    end

    it "exports schemas through the in-worker thread pool identically" do
      main_dir = Dir.mktmpdir("suma-ractor-export-main-")
      worker_dir = Dir.mktmpdir("suma-ractor-export-worker-")
      expected = SumaRactorProbes::EXPORT.call([export_manifest, main_dir])
      expect(in_ractor([export_manifest, worker_dir],
                       &SumaRactorProbes::EXPORT)).to eq(expected)
    end

    it "packages the GCR archive identically" do
      main_dir = Dir.mktmpdir("suma-ractor-gcr-main-")
      worker_dir = Dir.mktmpdir("suma-ractor-gcr-worker-")
      expected = SumaRactorProbes::GCR.call(register_inputs + [main_dir])
      expect(in_ractor(register_inputs + [worker_dir],
                       &SumaRactorProbes::GCR)).to eq(expected)
    end

    it "resolves URN artifacts identically" do
      main_dir = Dir.mktmpdir("suma-ractor-resolve-main-")
      worker_dir = Dir.mktmpdir("suma-ractor-resolve-worker-")
      expected = SumaRactorProbes::RESOLVE.call(register_inputs + [main_dir])
      expect(in_ractor(register_inputs + [worker_dir],
                       &SumaRactorProbes::RESOLVE)).to eq(expected)
    end
  end
end
