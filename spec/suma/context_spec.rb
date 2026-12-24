# frozen_string_literal: true

require "spec_helper"

RSpec.describe Suma::Context do
  describe ".current" do
    it "is one context for the calling Ractor" do
      expect(described_class.current).to equal(described_class.current)
    end

    it "is shared by the threads of the calling Ractor" do
      in_thread = Thread.new { described_class.current }.value
      expect(in_thread).to equal(described_class.current)
    end
  end

  describe ".reset!" do
    after { described_class.reset!(:reset_probe) }

    it "drops the memo under the key" do
      described_class.current.set(:reset_probe, 1)
      described_class.reset!(:reset_probe)
      expect(described_class.current.fetch(:reset_probe) { :rebuilt.to_s })
        .to eq("rebuilt")
    end
  end

  describe "#fetch" do
    let(:context) { described_class.new }

    it "runs the block once and memoizes" do
      calls = []
      2.times { context.fetch(:slot) { calls << :computed } }
      expect(calls).to eq([:computed])
    end

    it "memoizes a nil result without recomputing" do
      calls = []
      2.times { context.fetch(:slot) { calls << nil } }
      expect(calls).to eq([nil])
    end
  end

  describe "#set and #reset" do
    let(:context) { described_class.new }

    it "install and drop a slot" do
      context.set(:slot, :value)
      context.reset(:slot)
      expect(context.fetch(:slot) { :other.to_s }).to eq("other")
    end

    it "keep an installed slot readable" do
      context.set(:slot, :value)
      expect(context.fetch(:slot) { :other.to_s }).to eq(:value)
    end
  end

  describe "#output" do
    let(:context) { described_class.new }

    it "defaults to $stderr" do
      expect(context.output).to eq($stderr)
    end

    it "returns the installed sink" do
      context.output = StringIO.new
      expect(context.output).to be_a(StringIO)
    end

    it "restores the default on nil" do
      context.output = StringIO.new
      context.output = nil
      expect(context.output).to eq($stderr)
    end
  end

  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    after { described_class.reset!(:ractor_probe) }

    def slot_probe
      proc { |mod| mod.current.fetch(:ractor_probe) { :worker.to_s } }
    end

    def logging_probe
      proc do
        Suma::Utils.output = StringIO.new
        Suma::Utils.log("from the worker")
        Suma::Utils.output.string
      end
    end

    it "gets its own context: main Ractor slots never leak" do
      described_class.current.set(:ractor_probe, :main)
      expect(in_ractor(described_class, &slot_probe)).to eq("worker")
    end

    it "routes the worker's Utils.log to the worker's own sink" do
      expect(in_ractor(&logging_probe)).to eq("[suma] from the worker\n")
    end
  end
end
