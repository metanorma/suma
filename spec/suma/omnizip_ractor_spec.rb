# frozen_string_literal: true

require "spec_helper"

# omnizip is Ractor-safe by design: all mutable state lives in the
# per-Ractor Omnizip.context and no method is defined from a load-time
# Proc. Suma::RactorSupport.seal! only runs the spawner-side
# Omnizip.preload_for_ractor! (Ruby 3.3–3.4 workers cannot autoload).
module SumaOmnizipProbes
  ENTRIES = [
    ["concepts/a.yaml", "a: 1\n"].freeze,
    ["register.yaml", "---\n"].freeze,
  ].freeze
  TIME = Time.utc(2026, 1, 1).freeze

  # Writes the archive the way GcrPackage does, then reads it back.
  ARCHIVE = proc do |path|
    buffer = StringIO.new(String.new(encoding: Encoding::BINARY))
    Omnizip::Zip::OutputStream.open(buffer) do |stream|
      ENTRIES.each do |name, content|
        stream.put_next_entry(name, time: TIME)
        stream.write(content)
      end
    end
    File.binwrite(path, buffer.string)
    Omnizip::Zip::File.open(path) do |file|
      entries = file.entries
      contents = entries.map { |entry| file.get_input_stream(entry, &:read) }
      [entries.map(&:name), contents, File.binread(path)]
    end
  end
end

Suma::RactorSupport.seal!

RSpec.describe "omnizip in worker Ractors" do
  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    it "writes and reads an archive like the main Ractor" do
      main_path = File.join(Dir.mktmpdir("suma-omnizip-main-"), "x.gcr")
      worker_path = File.join(Dir.mktmpdir("suma-omnizip-worker-"), "x.gcr")

      expect(in_ractor(worker_path, &SumaOmnizipProbes::ARCHIVE))
        .to eq(SumaOmnizipProbes::ARCHIVE.call(main_path))
    end
  end
end
