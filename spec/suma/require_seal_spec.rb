# frozen_string_literal: true

require "spec_helper"
require "pathname"

# Suma::RequireSeal makes Kernel#require callable from a worker Ractor on
# Ruby 3.3–3.4 under Bundler (RubyGems' bundled-gems wrapper is defined
# from an unshareable Proc): the worker loads through the wrapped
# require, the main Ractor keeps the wrapper. Ruby 4.0's require is built
# in and the seal is a no-op there; the probes must still pass.
module SumaRequireSealProbes
  # A worker probe: a feature the main Ractor has loaded answers false
  # (already loaded) and the constant it defines is reachable.
  LOADED = proc do |feature|
    [require(feature), defined?(::Pathname) ? :defined : :missing]
  end
end

Suma::RequireSeal.seal!

RSpec.describe Suma::RequireSeal do
  describe ".seal!" do
    it "is idempotent" do
      expect(described_class.seal!).to be(true)
    end

    it "keeps Kernel.require answering in the main Ractor" do
      loaded = SumaRequireSealProbes::LOADED.call("pathname")
      expect([Kernel.require("pathname"), loaded])
        .to eq([false, [false, :defined]])
    end
  end

  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    it "requires a loaded feature like the main Ractor" do
      expect(in_ractor("pathname", &SumaRequireSealProbes::LOADED))
        .to eq([false, :defined])
    end
  end
end
