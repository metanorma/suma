# frozen_string_literal: true

require "spec_helper"

# Suma::OpenSslSeal seals the openssl gem's digest classes for worker
# Ractors: every method openssl defined from a load-time Proc is redefined
# through a shareable Proc, and the main Ractor keeps its behaviour.
module SumaOpenSslSealProbes
  SHA256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"

  # A worker probe takes Ractor-shareable arguments only.
  DIGEST = proc do |name|
    klass = OpenSSL::Digest.const_get(name)
    [klass.hexdigest("abc"), klass.digest("abc").bytesize,
     klass.new("abc").hexdigest]
  end
end

Suma::OpenSslSeal.seal!

RSpec.describe Suma::OpenSslSeal do
  describe ".seal!" do
    it "is idempotent" do
      expect(described_class.seal!).to be(true)
    end

    it "keeps the digests the gem computes in the main Ractor" do
      digest = SumaOpenSslSealProbes::DIGEST.call("SHA256")
      expect(digest).to eq([SumaOpenSslSealProbes::SHA256, 32,
                            SumaOpenSslSealProbes::SHA256])
    end
  end

  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    %w[MD5 SHA1 SHA224 SHA256 SHA384 SHA512].each do |name|
      it "computes #{name} like the main Ractor" do
        expect(in_ractor(name, &SumaOpenSslSealProbes::DIGEST))
          .to eq(SumaOpenSslSealProbes::DIGEST.call(name))
      end
    end
  end
end
