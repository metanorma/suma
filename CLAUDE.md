# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Overview

Suma is a Ruby gem for processing EXPRESS schemas (ISO 10303 STEP standards). It reads Metanorma site manifests, discovers EXPRESS schemas, compiles them into documentation, and can export/compare schemas.

## Commands

### Development

```bash
bundle install              # Install dependencies
rake spec                   # Run RSpec tests
rake rubocop                # Run RuboCop linter
rake                        # Run both tests and linter (default task)
rspec spec/path/to_spec.rb  # Run a single spec file
rspec spec/path/to_spec.rb:42  # Run a single test at line 42
```

### CLI usage

```bash
exe/suma build METANORMA_YAML                          # Build collection from site manifest
exe/suma build METANORMA_YAML --incremental --jobs 4   # Re-render changed schemas + dependents; parallel export
SUMA_SCHEMA_CACHE_DIR=.suma-cache exe/suma build METANORMA_YAML  # Reuse parsed models/outputs across builds
rake benchmark                                         # 1,000-schema synthetic corpus budget check
exe/suma build METANORMA_YAML --provenance provenance.json  # sha256 of inputs/outputs + toolchain
exe/suma build METANORMA_YAML --provenance provenance.json --sign sigstore  # optional signature (minisign|sigstore)
exe/suma export -o OUTPUT_DIR schema1.yml schema2.exp  # Export schemas (YAML manifest or .exp files)
exe/suma export -o OUTPUT_DIR --publication AP_LEADER_ID schemas.yaml  # Export an AP publication bundle (lead + USE-FROM closure)
exe/suma export --format owl -o OUT --urn BASE schemas.yaml  # Project the corpus to OWL/Turtle (one file per schema; add --corpus for a corpus ontology)
exe/suma export --format jsonschema -o OUT [--urn BASE] [--corpus] schemas.yaml  # Project to JSON Schema 2020-12 (per schema or combined corpus)
exe/suma compare TRIAL_SCHEMA REFERENCE_SCHEMA -v VER [--engine auto|eengine|native]  # Compare schemas, generate .changes.yaml
exe/suma compare ... -v VER --typed-output FILE --changelog --impact --manifest SCHEMAS_YAML  # Typed change manifest, changelog, impact analysis
exe/suma reformat PATH                                  # Reformat EXP files (use -r for recursive)
exe/suma generate-schemas METANORMA_YAML SCHEMAS_YAML  # Generate schema manifest from site manifest
exe/suma extract-terms SCHEMA_YAML GLOSSARIST_DIR -u URN   # Extract EXPRESS entity concepts to Glossarist v3 format
exe/suma extract-terms ... --edition 3 --language-codes fra deu  # Provenance + linked localizations
exe/suma ingest-translations CONCEPTS_DIR TRANSLATIONS_FILE [-o OUT]  # Overlay translated localized-concept content onto extracted concepts
exe/suma resolve URN --manifest SCHEMAS_YAML --concepts DIR --register register.yaml -o OUT  # Emit canonical JSON + HTML
exe/suma resolve --all --manifest SCHEMAS_YAML --concepts DIR --register register.yaml -o OUT  # Emit every URN artifact
exe/suma package-gcr CONCEPTS_DIR --register register.yaml --shortname ID --version V --title T --description D -o OUT  # Package concepts into a .gcr archive
exe/suma serve ARTIFACTS_DIR --port 2113  # Serve resolved URN artifacts with Accept negotiation
exe/suma generate-register SCHEMA_YAML OUT_DIR -u URN --id ID --ref REF  # Generate hierarchical register.yaml from schema manifest
exe/suma validate links SCHEMAS_FILE DOCS_PATH          # Validate EXPRESS cross-reference links
exe/suma validate closure SCHEMAS_MANIFEST [DOCUMENTS_PATH]  # Referential closure: every reference resolves (exit 1 on violations)
exe/suma validate closure ... --sarif FILE|- / --format sarif  # SARIF 2.1.0 diagnostics (every validate/delivery gate accepts --sarif FILE|-)
exe/suma validate anchors SCHEMA_DOCS_PATH              # Rendered docs: every xref and in-page link resolves (exit 1 on dead links)
exe/suma query entity SCHEMA.ENTITY --manifest SCHEMAS_YAML  # Entity detail: supertypes, subtypes, attributes, where rules, interfaces
exe/suma query usages NAME --manifest SCHEMAS_YAML      # Declaration sites referencing NAME across the corpus
exe/suma query schema SCHEMA_ID --manifest SCHEMAS_YAML  # Schema counts, interfaces, dependency closure, dependents
exe/suma query path FROM TO --manifest SCHEMAS_YAML    # Shortest directed interface path between two schemas
exe/suma query search PATTERN --manifest SCHEMAS_YAML [--kind KIND] [--regex]  # Search declared element names (case-insensitive)
exe/suma mcp --manifest SCHEMAS_YAML [--urn URN] [--concepts DIR --register register.yaml]  # Serve the corpus over MCP (stdio JSON-RPC)
```

## Schema profiles

Suma works with any schema collection. `Suma::SchemaProfile` declares how schema
identifiers and paths map to types (`ExpressSchema::Type`), how
identifiers become display names (`SchemaNaming`), and the ordered
register categories (`SchemaCategory`). Registered profiles: `iso10303`
(default; STEP conventions incl. `/applications/` → application
protocol), `generic` (no STEP conventions), and `ifc` (buildingSMART
IFC editions: standalone classification, `IFC4`-style edition names via
`/\Aifc\d+(x\d+)*\z/`). The CLI takes `--profile` on `export`,
`extract-terms`, and `generate-register`.

## ISO 10303 AP publications

An AP publication is a lead schema (the AP's ARM/MIM) bundled with the
module/resource schemas it USEs. `Suma::Publication` computes the
transitive USE-FROM/REFERENCE closure from the parsed EXPRESS interfaces
and resolves it against a schema manifest; `export --publication ID`
writes the bundle flat under `<output>/<lead_id>/`. In the register,
the "Application Protocols" category groups each AP's ARM/MIM under a
per-publication parent section.

## Architecture

### Core pipeline (build command)

1. `Processor.new(...).run` receives a Metanorma site manifest YAML
2. `SiteConfig` reads the site manifest, finds collection YAML paths
3. `CollectionConfig` extends `Metanorma::Collection::Config` with a `CollectionManifest` that discovers `schemas.yaml` files
4. `ManifestTraverser` walks the manifest tree (`expand_schemas_only`, `export_schema_config`, `remove_schemas_only_sources`); `SchemaDiscovery` loads each `schemas.yaml` and builds doc sub-trees
5. `SchemaCollection` loads all discovered schemas via `Expressir`, exports plain `.exp` files, and compiles documentation via `SchemaCompiler` + `SchemaTemplate::Plain|Document` (Metanorma `.adoc` → XML/HTML)
6. `SchemaExporter` handles exporting schemas to a directory (with optional ZIP packaging)

### Key classes

- **`ExpressSchema`** — wraps a single EXPRESS schema file; parses via `Expressir::Express::Parser`, can output plain or annotated `.exp`. Includes nested `Type` module for schema classification (resource/module_arm/module_mim/business_object_model/core_model/standalone) based on ID suffixes and path segments
- **`SchemaCategory`** — value object mapping `ExpressSchema::Type` to a register/export category (id, label, prefix, types, directory). Single source of truth for category identity across `SchemaExporter`, `SchemaNaming`, and `RegisterManifestGenerator`
- **`Urn`** — value object encapsulating ISO URN semantics (wildcard stripping, base/alias split, leaf composition for `for_schema`/`for_term`/`for_entity`)
- **`TermExtractor`** — extracts EXPRESS entity concepts from a schema manifest into Glossarist v3 YAML format. Generates definitions with URN cross-references, processes remarks into notes, and resolves EXPRESS xrefs to URN mentions. Assigns stable UUIDv5 identifiers
- **`TranslationIngester`** — T5 translation ingestion: overlays a YAML sequence of localized-concept entries (keyed by `concept_id` or localized UUID) onto extracted concepts through the Glossarist/lutaml framework. Entry fields win; omitted fields keep the source-language content; a new language is created with the same UUIDv5 convention as the linked localizations, and the persisted localization "id" is preserved (Glossarist parses it as `#id`, not `#uuid`)
- **`RegisterManifestGenerator`** (file: `lib/suma/register_manifest_generator.rb`) — generates a Glossarist v3 `register.yaml` with hierarchical sections from a schema manifest. Classifies schemas via `ExpressSchema::Type` (DRY), delegates naming to `SchemaNaming` (OCP), orders resources before modules. Uses the Section model's `children` field for hierarchy
- **`SchemaNaming`** — pure module that converts EXPRESS schema IDs to human-readable display names. Strips type suffixes (`_schema`/`_arm`/`_mim`/`_bom`), title-cases with acronym preservation (AIC, AEC, BREP, 2D, 3D…), lowercases function words, appends type labels (ARM/MIM)
- **`SchemaTemplate::Plain` / `SchemaTemplate::Document`** — pure renderers for the AsciiDoc body fed to Metanorma (no I/O, no schema knowledge). Both render the schema through `formatted_hyperlinked_adoc` (live cross-references) under the shared `Anchors` block, which emits one `[[id]]` per linkable element — schema-qualified ids plus bare `entity.attribute` pairs, matching Expressir's two xref forms. `Plain` produces HTML+XML for top-level schemas; `Document` produces XML-only for schemas-only entries. `validate anchors` verifies zero dead links in rendered docs
- **`AnchorValidator`** — T4 dead-link gate: for every rendered `doc_*.adoc` + `doc_*.html`, each `<<target,...>>` xref must have an anchor in the HTML (unresolved xrefs are silently dropped by the renderer) and every in-page `href="#..."` must hit an id; cross-document xrefs are out of scope. `validate anchors SCHEMA_DOCS_PATH` exits 1 on violations
- **`SchemaCompiler`** — orchestrates one schema's compilation: writes adoc + config, invokes `Metanorma::Compile`. Templates are injected via the constructor (composition over inheritance). A render key over adoc, config, schema source, and `Provenance.render_toolchain` is stored in `.suma-render-key` beside the outputs; an unchanged key with the requested outputs present reuses them without invoking Metanorma
- **`SchemaCollection`** — orchestrates processing of all schemas from a config; selects `Plain` for top-level schemas and `Document` for schemas-only entries
- **`SchemaExporter`** — standalone export of schemas from manifest or `.exp` files to a directory, with optional ZIP
- **`CollectionManifest`** — pure data model (lutaml attributes + YAML mappings) for one node of a Metanorma collection manifest. No imperative methods
- **`ManifestTraverser`** — tree-walking service over a `CollectionManifest` (`find_schemas_only`, `export_schema_config`, `expand_schemas_only`, `remove_schemas_only_sources`)
- **`SchemaDiscovery`** — schema-config I/O service on a single manifest node (`load_config` from `schemas.yaml`, `build_doc_entries`, `build_added_manifest`)
- **`SchemaIndex`** — O(1) lookup index for schema and element names, used by `LinkValidator`
- **`NativeSchemaDiffer`** — S11 eengine-free EXPRESS diff: compares two parsed schemas by declaration kind (entity/type/function/procedure/rule/constant/subtype constraint) and returns `Expressir::Changes::SchemaChange` ItemChanges with deterministic eengine-style descriptions (supertypes/ABSTRACT/attributes/where rules for entities, underlying/where for types, parameters/return for routines, applies-to/expressions, constant type/value); `SchemaComparer` selects `--engine auto|eengine|native` (auto prefers eengine, `EENGINE_DISABLED=true` forces native); mappings are out of native scope
- **`ChangeClassification` / `ChangeManifest` / `ChangeImpact`** — S3 typed change ontology: eengine actions are classified (additive/compatible/breaking/editorial), the typed manifest (`change-entry` records via lutaml) is emitted alongside `.changes.yaml` with a markdown changelog, and impact analysis walks `CorpusGraph#dependents_of` to report affected schemas and AP publications
- **`Mcp::Server`** — S8 Model Context Protocol server over stdio: `#handle` is a pure JSON-RPC 2.0 dispatcher (initialize/ping/tools/resources; -32601/-32602/-32700 protocol errors, tool-level `isError` results) exposing `Query` tools (`list_schemas`, `get_schema`, `get_entity`, `find_usages`, `search_elements`, `find_dependents`, `resolve_urn`) and `suma://schema|entity/...` resources; `#run` is the newline-delimited loop behind `suma mcp`
- **`Query`** — S7 corpus query surface (`suma query entity|usages|schema|path|search`): loads a schema manifest once, reuses `CorpusGraph` for interface/closure facts, indexes declared elements and reference sites (attribute domains, SELECT branches, aggregates, subtype lists/expressions, subtype constraints, interfaces with rename resolution), and returns plain data for terminal/JSON/YAML output. Unknown schema/element/name exits 1; usage errors exit 2
- **`CorpusGraph`** — the declared-element graph of a whole schema collection: schemas, declared elements, USE/REFERENCE interface edges; the resolution substrate for `ClosureValidator` (and later change-impact/incremental builds)
- **`Diagnostics::Sarif`** — S10 SARIF 2.1.0 emitter for all validation gates: builds logs from uniform result hashes `{rule_id, level, message, file, line, region}` with a sorted stable rule catalog (`SUMA_CLOSURE_UNRESOLVED`, `SUMA_LINK_UNRESOLVED`, `SUMA_ANCHOR_DEAD`, `SUMA_SVGMAP_*`, `SUMA_MAPPING_DRIFT`, `SUMA_DELIVERY_BROKEN_*`), cwd-relative forward-slash URIs, region lines, deterministic result ordering; `Diagnostics::Adapters` translates each validator's findings; every gate's CLI accepts `--sarif FILE|-` (closure also `--format sarif`) without changing exit codes
- **`ClosureValidator`** — S1 referential closure: extracts every EXPRESS-internal reference (attribute domains, SELECT/aggregate branches, where-rule expressions, subtype constraints, supertype/subtype lists, rule applies-to, interfaces) and resolves it against a `CorpusGraph`; zero violations is the corpus well-formedness gate (`rake closure`)
- **`OwlProjection`** — S2 formal semantics: projects a parsed corpus into OWL/Turtle. Entities → `owl:Class`; `SUBTYPE OF` → `rdfs:subClassOf`; SELECT → `owl:unionOf`; enums → `owl:oneOf` named individuals; simple type aliases → `rdfs:Datatype`; explicit/derived/inverse attributes → object/datatype properties attached through named `owl:Restriction` nodes (cardinality from optionality and aggregate bounds); WHERE rules and DERIVE/INVERSE clauses → annotated (`rdfs:comment`) constraints. IRIs come from `Urn` (`<base>:tech:<schema>.<element>`), per-schema ontologies declare `owl:imports` for their `USE FROM`/`REFERENCE` targets, and the corpus ontology imports every schema. `#validate` checks materialization, property declarations, orphan classes, and superclass acyclicity. Output contains no blank nodes, so projections are deterministic and golden-comparable
- **`JsonSchemaProjection`** — S9 EXPRESS → JSON Schema 2020-12: per-schema documents (`$id` `<base>:tech:<schema>`, `$defs` for every entity/type) or one `corpus_document` embedding each schema as a `$id`-bearing resource; entities use `allOf` for supertypes, leaf closed-world (`additionalProperties:false` standalone, `unevaluatedProperties:false` with supertypes; extended entities stay open because JSON Schema's `additionalProperties` does not see `allOf`), SELECT `oneOf`, ENUMERATION `enum`, aggregates with bounds/`uniqueItems` (ARRAY fixed length `hi-lo+1`), STRING width bounds, WHERE/remarks descriptions; `#validate_document` checks refs, coverage, and dangling defs. Golden fixtures under `spec/fixtures/jsonschema`
- **`SchemaCache`** — content-addressed on-disk store for generated `.exp` output and parsed Expressir repositories. Keys compose source bytes with the Expressir version (plus Suma/Marshal versions for parsed entries), so a hit is equivalent to a fresh build. Enabled by `SUMA_SCHEMA_CACHE_DIR`; hit/miss counters expose parse reuse. **`NullCache`** is the disabled-mode null object
- **`BuildPlan`** — incremental-build decision: hashes every schema source, diffs against the persisted state, and expands changed schemas to their transitive dependents through `CorpusGraph`. State defaults to `plain_schemas/.suma-build-state.json`; `SchemaCollection#rebuild_targets` is the build-facing query
- **`SiteBuild`** — T3 site freshness: keys every source file under the site root (excluding generated trees, render copies, and the Relaton cache) plus the render toolchain, records the key and produced files in `_site/.suma-site-build.json`, and lets `Processor` skip the collection render when nothing changed. Generated per-document artifacts (`document*.xml*`, `*_index.html`, `*.err.html`, `*.log.txt`, temp files) are never treated as inputs
- **`OutputCanonicalizer`** — T3 determinism: Metanorma assigns random UUIDs to manifest nodes without identifiers and stamps rendered documents with a random 8-letter root type. This pass rewrites those to position-derived UUIDv5s and a fixed marker in the emitted manifest and root XML, while preserving UUIDs that occur in source YAML, so identical builds are byte-identical
- **`WorkerPool`** — bounded worker pool for independent per-schema work. Schema export runs in the pool (`build --jobs N`); Metanorma document compilation stays sequential and composes with `StagedCollectionBuilder`'s process isolation
- **`Context`** — tier 2 of the Ractor contract: per-Ractor mutable state (`Ractor.current[KEY]`; `fetch(key) { build }`/`set`/`reset`; the `Utils.log` sink). Holds the `Utils.output` sink and the `Eengine::Wrapper` path memo; nothing mutable crosses a Ractor boundary
- **`RactorSupport`** — tier 1 plumbing: `main_ractor?`, `shareable(value)`, and `seal!` — the one main-Ractor call before spawning workers (preloads every suma autoload for Ruby < 3.4, publishes `Provenance.render_toolchain` shareable, seals rdf/openssl/Pathname/require via the seals below, calls `Omnizip.preload_for_ractor!` and `Expressir.warm_for_ractors!` when their installed gems have them)
- **`RdfSeal`** — seals the third-party rdf gem for workers: shareable `RDF::URI` (a frozen null mutex replaces the per-URI Mutex), sealed `RDF.config` / literal datatype map / URI constants / format registry, per-Ractor URI intern cache and N-Triples serializer (`Context` slots), and every load-time Proc-defined method (late-bound `RDF::Util::Aliasing` aliases, vocabulary term accessors) redefined through a shareable Proc; main-Ractor behaviour unchanged
- **`OpenSslSeal`** — the openssl digest classes are defined from load-time Procs; their constructors and singleton `digest`/`hexdigest` are redefined through shareable Procs (glossarist's UUIDv5 is the first worker caller)
- **`PathnameSeal`** — Ruby 3.3–3.4's `Pathname::SAME_PATHS` is a top-level Proc no worker may read; swapped for a shareable one with the same body so `relative_path_from` runs in a worker (no-op on 4.0)
- **`RequireSeal`** — Ruby 3.3–3.4's Bundler-wrapped `Kernel#require` (RubyGems' bundled-gems Proc) is uncallable in a worker; redefined through a shareable Proc that keeps the wrapper in main and routes a worker to the wrapped require, after loading the lazily-required engines the worker paths reach (lutaml YAML, glossarist transforms). No-op on 4.0
- **omnizip** — the ZIP library (GCR packaging, schema-export ZIP) is Ractor-safe by design (per-Ractor `Omnizip.context`, no load-time Proc methods); `seal!` calls `Omnizip.preload_for_ractor!` in the main Ractor for Ruby 3.3–3.4 workers (plugin snapshot, ffi binding, Ractor-safe native init)
- Guard specs: `ractor_constants_spec.rb` (every `Suma` constant shareable), `ractor_conformance_spec.rb` (every API's parity in a worker; parse-dependent examples need expressir >= 2.5.32, the Ractor-safe line `lutaml/expressir#924`), `rdf_seal_spec.rb`, `open_ssl_seal_spec.rb`, `omnizip_ractor_spec.rb`, `pathname_seal_spec.rb`, `require_seal_spec.rb`
- **`UrnResolver`** — S4 dereferenceable identity: resolves `tech:` schema/element URNs from a manifest, `term:` concept URNs from Glossarist documents, and the dataset URN from `register.yaml`; emits canonical JSON plus a static HTML document per URN at a path derived from the URN itself. Every URN the register emits resolves against the artifact set
- **`ArtifactServer`** — T2 development server for the resolved artifact tree (`serve DIRECTORY`): dependency-free TCP responder negotiating JSON vs HTML by the Accept header at URN-derived paths; production hosting maps the same paths statically
- **`GcrPackage`** — T2 packaging (`package-gcr`): bundles extracted concepts into a GCR archive for the Glossarist Vocabulary Browser — `metadata.yaml` (identity, statistics, schema_version), `register.yaml`, and `concepts/` in the browser's canonical flat format (`termid`, `term`, `{lang}` blocks). Standard variant only; `created_at` is injectable for byte-reproducible archives
- **`Provenance`** — S5 build provenance: sha256 of every input and output (files or directory trees) plus Ruby/Expressir/Suma toolchain versions, written as canonical JSON by `build --provenance FILE`. `Provenance.verify` recomputes the digests independently and reports unrecorded files under the recorded output roots (`_site`, `schema_docs`, `plain_schemas`); explicit exclusions cover build metadata such as the site state file and staged store. `build --sign minisign|sigstore` (with `--sign-key` where needed) optionally signs the manifest, and `bin/release_provenance` signs keylessly with cosign in the release workflow (`SUMA_PROVENANCE_SIGN`). `Provenance.render_toolchain` keys rendered-document reuse
- **`LinkValidator`** — validates EXPRESS cross-reference links against a `SchemaIndex`; returns `LinkValidationResult` structs for unresolved links
- **`Delivery::SvgmapBinder`** — assembly-time cross-schema hotspot binding: schema pages compile standalone, so their svgmaps' `<<express:other_schema[.entity]>>` items stay erefs with no bibliography entry and their figure hotspots ship as raw ordinals. This pass rewrites the ordinals onto the owning schema pages (`../<schema>/doc_<schema>.html#<schema>.<entity>`), driven by each page's presentation XML (which keeps the svgmap's `target[@href=ordinal]` erefs) and checked against the schema_docs anchor index; targets with no live anchor keep their ordinals for the verifier's hotspot gate. Runs at the end of `SchemaCollection#compile` and standalone as `delivery bind-svgmaps`; idempotent

### CLI structure

- `Suma::Cli::Core` (Thor subclass) — top-level CLI entrypoint
- Subcommands delegate to `Cli::Build`, `Cli::Export`, `Cli::Compare`, `Cli::Validate`, `Cli::Reformat`, `Cli::GenerateSchemas`, `Cli::ExtractTerms`, `Cli::GenerateRegister`, `Cli::ConvertJsdai`
- Thor extension (`ThorExt::Start`) adds `-h`/`--help` support and error formatting

### Terminology extraction (extract-terms / generate-register)

The `extract-terms` command reads an EXPRESS schema manifest, parses each `.exp` file via `Expressir`, and emits Glossarist v3 concept YAML with:
- Entity definitions using URN cross-references (`{{urn:...term,entity data type}}`, `{{urn:...term,entity}}`)
- Entity remarks processed into notes (first-sentence extraction, redundant note removal, invalid reference filtering)
- Domain classification via `ExpressSchema::Type` (resource vs application module)
- Section references for hierarchical grouping
- Provenance on every concept: the source schema citation, the entity URN under `sourced_from`, and the owning edition/version
- Linked localizations: `--language-codes` emits additional `localizations` of the same managed concept (same stable UUID, per-language localized UUIDs); the text is the source-language content until translations are supplied

The `generate-register` command reads the same schema manifest and emits `register.yaml` with hierarchical sections:
- Top-level groups: Resources (133) before Application Modules (1123)
- Child sections use human-readable names from `SchemaNaming` (e.g. "Resource: Topology", "Module: Activity (ARM)")
- Parent group IDs are included in concept metadata so the concept-browser can filter by group

### External dependencies

- **expressir** — EXPRESS schema parsing and manifest handling
- **metanorma** — document compilation (`.adoc` → XML/HTML/PDF)
- **lutaml** — YAML/XML model serialization (the renamed lutaml-model line; used in `SiteConfig`, `CollectionConfig`)
- **glossarist** — term extraction output format
- **rdf / rdf-turtle** — OWL projection serialization (already required through glossarist; no direct gemspec entry)
- **eengine** (optional, external binary) — schema comparison via `Eengine::Wrapper`

### Schema comparison flow

The `compare` command uses an external `eengine` binary to diff two EXPRESS schemas, producing XML. `EengineConverter` then converts that XML into a `.changes.yaml` file managed by `Expressir::Changes::SchemaChange`.

## Code style

- Ruby 3.0+ with `frozen_string_literal: true` in every file
- RuboCop with performance, rake, and rspec plugins; inherits from riboseinc OSS guide
- Some CLI files are excluded from RuboCop in `.rubocop.yml`
- Internal library code uses Ruby `autoload` (defined in the immediate parent namespace's file); no `require_relative`
- No `send` to call private methods, no `instance_variable_set`/`get`, no `respond_to?` for type checking
- Use `Utils.log` for user-facing output (writes to `$stderr`, prefix `[suma]`; `level: :debug` gated by `SUMA_DEBUG`)

## Release integrity (fleet contracts) — learned 2026-11-16

These rules exist because 0.5.43 shipped with its schema templates calling `metanorma-plugin-lutaml`'s `formatted_hyperlinked_adoc_listing` without a gemspec declaration of that gem — paired with 0.7.69, Liquid rendered `nil` silently and every schema page lost its listing (issue suma#211; found by TRThurman, not by us).

1. **Every cross-gem method the templates call is a declared gemspec dependency with an explicit floor.** A method that exists only in an unreleased sibling makes this gem uninstallable-with-prereleases and silently broken with released ones.
2. **Renderer-affecting changes carry positive content assertions**: assert the built dummy collection's schema pages CONTAIN a listing (`<pre>` with `END_SCHEMA`) — never only absence-of-error.
3. **Gemspec/floor bumps move only after CI proves them on figure-bearing corpora** (smol, part2). The dummy collection is the unit harness, not the integration surface: 0.7.71 passed it and FATALed smol's express-g staging.
4. **Verifier checks rescue external-tool failures**: a datum that fails to parse (Expressir::Express::Error::SchemaParseFailure) is a finding counted under its cap, never a crash of the whole verify (0.5.44).
5. **VERSIONING: the GHA release workflow owns it exclusively** (`release -f next_version=x.y.z`); never edit `version.rb` to bump a version.
