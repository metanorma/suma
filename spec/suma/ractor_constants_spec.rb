# frozen_string_literal: true

require "spec_helper"

# Tier 1 of the Ractor architecture: every load-time table suma owns is
# deep-frozen where it is defined, and the third-party state it reads (the
# rdf gem's vocabulary, URI and format tables) is sealed by Suma::RdfSeal,
# so a worker Ractor reads the same objects as the main Ractor. A new
# unshareable constant fails here.
RSpec.describe "Suma load-time constants" do
  def unshareable_constants(mod)
    mod.constants(false).each_with_object([]) do |name, found|
      value = mod.const_get(name, false)
      if nested?(mod, value)
        found.concat(unshareable_constants(value))
      elsif !Ractor.shareable?(value)
        found << "#{mod.name}::#{name}"
      end
    end
  end

  def nested?(parent, child)
    child.is_a?(Module) && child.name.to_s.start_with?("#{parent.name}::")
  end

  it "are shareable for worker Ractors", if: RACTOR_WORKERS do
    Suma::RactorSupport.seal!

    expect(unshareable_constants(Suma)).to eq([])
  end

  it "freeze the category tables", if: !RACTOR_WORKERS do
    expect(Suma::SchemaCategory::ALL).to all(be_frozen)
  end

  it "freeze the profile rules", if: !RACTOR_WORKERS do
    expect(Suma::SchemaProfile::ISO_10303.rules).to all(be_frozen)
  end
end
