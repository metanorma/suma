# frozen_string_literal: true

require "spec_helper"

# Suma::PathnameSeal swaps Pathname::SAME_PATHS (a Proc whose self is the
# main object, unreadable from a worker on Ruby 3.3–3.4) for a shareable
# one, so Pathname#relative_path_from runs in a worker as in the main
# Ractor. Ruby 4.0 has no such constant; the seal is a no-op there and
# the worker probes must still pass.
module SumaPathnameSealProbes
  # Worker probes take Ractor-shareable arguments only.
  RELATIVE = proc do |paths|
    from = Pathname.new(paths.first)
    from.relative_path_from(Pathname.new(paths.last)).to_s
  end
end

Suma::PathnameSeal.seal!

RSpec.describe Suma::PathnameSeal do
  describe ".seal!" do
    it "is idempotent" do
      expect(described_class.seal!).to be(true)
    end

    it "keeps the relative paths the main Ractor computes" do
      paths = ["/a/b/c", "/a/b"]
      expect(SumaPathnameSealProbes::RELATIVE.call(paths)).to eq("c")
    end
  end

  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    it "computes a relative path like the main Ractor" do
      paths = ["/a/b/c/d", "/a/b"]
      expect(in_ractor(paths, &SumaPathnameSealProbes::RELATIVE)).to eq("c/d")
    end

    it "climbs with .. like the main Ractor" do
      paths = ["/a/b", "/c/d"]
      expect(in_ractor(paths, &SumaPathnameSealProbes::RELATIVE))
        .to eq(SumaPathnameSealProbes::RELATIVE.call(paths))
    end
  end
end
