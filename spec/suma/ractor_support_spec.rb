# frozen_string_literal: true

require "spec_helper"

RSpec.describe Suma::RactorSupport do
  describe ".main_ractor?" do
    it "is true in the main Ractor" do
      expect(described_class.main_ractor?).to be(true)
    end

    it "is false inside a worker Ractor", if: RACTOR_WORKERS do
      expect(in_ractor(described_class, &:main_ractor?)).to be(false)
    end
  end

  describe ".shareable" do
    let(:published) do
      described_class.shareable("ruby" => RUBY_VERSION, "gems" => ["a"])
    end

    it "deep-freezes the value" do
      expect(published["gems"]).to be_frozen
    end

    it "hands the value to a worker unchanged", if: RACTOR_WORKERS do
      probe = proc { |value| [Ractor.shareable?(value), value["ruby"]] }
      expect(in_ractor(published, &probe)).to eq([true, RUBY_VERSION])
    end
  end

  describe ".preload!" do
    it "resolves every suma autoload" do
      described_class.preload!
      pending_autoloads = Suma.constants(false).select do |name|
        Suma.autoload?(name)
      end
      expect(pending_autoloads).to eq([])
    end

    it "resolves the nested namespaces" do
      described_class.preload!
      nested = [Suma::Cli.autoload?(:Core), Suma::Delivery.autoload?(:Pack)]
      expect(nested).to eq([nil, nil])
    end
  end

  describe ".seal!" do
    before { described_class.seal! }

    it "publishes a shareable render toolchain", if: RACTOR_WORKERS do
      expect(Ractor.shareable?(Suma::Provenance.render_toolchain)).to be(true)
    end

    it "publishes a shareable digest" do
      expect(Suma::Provenance.render_toolchain_digest).to be_frozen
    end

    it "keeps the digest equal to the computed identity" do
      computed = Digest::SHA256.hexdigest(JSON.generate(Suma::Provenance.render_toolchain))
      expect(Suma::Provenance.render_toolchain_digest).to eq(computed)
    end

    it "is idempotent" do
      digest = Suma::Provenance.render_toolchain_digest
      described_class.seal!
      expect(Suma::Provenance.render_toolchain_digest).to eq(digest)
    end
  end

  describe "Provenance.seal! inside a worker Ractor", if: RACTOR_WORKERS do
    def seal_message_probe
      proc do
        Suma::Provenance.seal!
      rescue Suma::Error => e
        e.message
      end
    end

    it "states the contract instead of raising an isolation error" do
      expect(in_ractor(&seal_message_probe)).to include("Suma::RactorSupport.seal!")
    end
  end
end
