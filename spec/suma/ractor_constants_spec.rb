# frozen_string_literal: true

require "spec_helper"

# Tier 1 of the Ractor architecture: every load-time table suma owns is
# deep-frozen where it is defined, so a worker Ractor reads the same
# objects as the main Ractor. A new unshareable constant fails here.
#
# The ledger lists what cannot be sealed from suma: the OWL vocabularies
# are rdf-gem Modules (unshareable by construction), so the projection
# stays a main-Ractor operation (Suma::OwlProjection).
RSpec.describe "Suma load-time constants" do
  let(:main_ractor_only) do
    %w[
      Suma::OwlProjection::BUILTIN_RANGES
      Suma::OwlProjection::DATA_RANGES
      Suma::OwlProjection::OWL
      Suma::OwlProjection::RDFS
      Suma::OwlProjection::XSD
    ]
  end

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
    Suma::RactorSupport.preload!
    expect(unshareable_constants(Suma).sort).to eq(main_ractor_only.sort)
  end

  it "freeze the category tables", if: !RACTOR_WORKERS do
    expect(Suma::SchemaCategory::ALL).to all(be_frozen)
  end

  it "freeze the profile rules", if: !RACTOR_WORKERS do
    expect(Suma::SchemaProfile::ISO_10303.rules).to all(be_frozen)
  end
end
