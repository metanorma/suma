# frozen_string_literal: true

require_relative "../lib/suma"
require_relative "../lib/suma/jsdai"
require "tempfile"
require "tmpdir"
require "stringio"

# The spawner-side step the Ractor specs rely on: rubyzip's load-time
# Proc-defined methods are made shareable as the gem loads, so the seal
# is installed before any spec file requires it.
Suma::ZipSeal.install!

# Worker Ractors run on MRI everywhere except Windows (scheduler limits).
RACTOR_WORKERS = RUBY_ENGINE == "ruby" && defined?(Ractor) &&
  !Gem::Platform.local.os.match?(/mingw|mswin|windows/)

# Ruby 3.x exposes Ractor#take; Ruby 4 replaced it with Ractor#value.
def ractor_value(ractor)
  ractor.respond_to?(:value) ? ractor.value : ractor.take
end

# Run +block+ in a fresh worker Ractor and return its result.
def in_ractor(*, &)
  ractor_value(Ractor.new(*, &))
end

RSpec.configure do |config|
  # Enable flags like --only-failures and --next-failure
  config.example_status_persistence_file_path = ".rspec_status"

  # Disable RSpec exposing methods globally on `Module` and `main`
  config.disable_monkey_patching!

  config.expect_with :rspec do |c|
    c.syntax = :expect
  end
end

def strip_uuid(str)
  str.gsub(
    /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/,
    "redacted_uuid",
  ).gsub("'redacted_uuid'", "redacted_uuid")
end
