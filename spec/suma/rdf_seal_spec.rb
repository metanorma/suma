# frozen_string_literal: true

require "spec_helper"
require "rdf/turtle"
require "stringio"

# Suma::RdfSeal seals the third-party rdf gem for worker Ractors: the
# URI/config/vocabulary/format tables become shareable global read-only
# content, the intern cache and the N-Triples serializer become per-Ractor
# state, and every load-time Proc-defined method (late-bound aliases,
# vocabulary term accessors) is redefined through a shareable Proc. The
# main Ractor keeps the gem's original behaviour.
module SumaRdfSealProbes
  TRIPLE = [RDF::URI("http://e/s"), RDF::URI("http://e/p"), RDF::URI("http://e/o")].freeze
  # Built before the seal: Ruby 4.1 refuses to copy its Mutex into a worker
  # unless the seal swaps it (can not copy Array object).
  PRE_SEAL_URI = RDF::URI("http://e/pre")

  # A worker probe takes Ractor-shareable arguments only.
  TURTLE = proc do |triple|
    graph = RDF::Graph.new
    graph << triple
    RDF::Turtle::Writer.buffer { |writer| writer << graph }
  end
end

Suma::RdfSeal.seal!

RSpec.describe Suma::RdfSeal do
  describe ".seal!" do
    it "is idempotent" do
      expect(described_class.seal!).to be(true)
    end

    it "keeps the attributed vocabulary terms in the main Ractor" do
      expect(RDF::RDFS.label.label.to_s).to eq("label")
    end

    it "keeps the late-bound writer alias dispatching to the subclass" do
      output = StringIO.new
      RDF::Turtle::Writer.new(output) do |writer|
        writer.insert_statement(RDF::Statement(*SumaRdfSealProbes::TRIPLE))
      end
      expect(output.string).to include("<http://e/s>")
    end
  end

  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    it "reads the sealed config" do
      expect(in_ractor { RDF.config.cache_size }).to eq(RDF.config.cache_size)
    end

    it "reads a vocabulary term as a fresh per-Ractor term" do
      expect(in_ractor { RDF::RDFS.Class.to_s }).to eq("http://www.w3.org/2000/01/rdf-schema#Class")
    end

    it "resolves a worker term by URI (attributes are not published)" do
      expect(in_ractor { [RDF::RDFS.label.to_s, RDF::RDFS.label.label] })
        .to eq(["http://www.w3.org/2000/01/rdf-schema#label", nil])
    end

    it "builds a typed literal through the sealed datatype map" do
      expect(in_ractor { RDF::Literal.new(1).datatype.to_s })
        .to eq("http://www.w3.org/2001/XMLSchema#integer")
    end

    it "serializes a graph to Turtle through the sealed format tables" do
      turtle = in_ractor(SumaRdfSealProbes::TRIPLE, &SumaRdfSealProbes::TURTLE)
      expect(turtle).to include("<http://e/s> <http://e/p> <http://e/o> .")
    end

    it "copies a URI built before the seal into the worker" do
      expect(in_ractor(SumaRdfSealProbes::PRE_SEAL_URI, &:to_s))
        .to eq("http://e/pre")
    end

    it "serializes a term through the per-Ractor N-Triples writer" do
      expect(in_ractor { RDF::URI("http://e/x").to_base }).to eq("<http://e/x>")
    end
  end
end
