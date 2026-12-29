# frozen_string_literal: true

module Suma
  # S10 shared diagnostics layer: uniform result adapters for the
  # validation gates and the SARIF 2.1.0 emitter.
  module Diagnostics
    autoload :Adapters, "suma/diagnostics/adapters"
    autoload :Sarif, "suma/diagnostics/sarif"
  end
end
