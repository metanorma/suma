# frozen_string_literal: true

require "spec_helper"

# Suma::ZipSeal seals rubyzip for worker Ractors: the bodies rubyzip
# defined from load-time Procs (the Dirtyable wrappers, the Entry
# predicates, the filesystem adapters) become shareable as the gem loads,
# and the Singleton instances and read-only tables a worker reads are
# published. The main Ractor keeps the gem's behaviour.
module SumaZipSealProbes
  ENTRIES = [
    ["concepts/a.yaml", "a: 1\n"].freeze,
    ["register.yaml", "---\n"].freeze,
  ].freeze

  # Writes the archive the way GcrPackage does (a streamed entry, whose
  # size rubyzip learns only at close) and reads it back.
  ARCHIVE = proc do |path|
    time = Zip::DOSTime.from_time(Time.utc(2026, 1, 1))
    buffer = Zip::OutputStream.write_buffer do |stream|
      ENTRIES.each do |name, content|
        stream.put_next_entry(Zip::Entry.new(path, name, time: time))
        stream.write(content)
      end
    end
    File.binwrite(path, buffer.string)
    Zip::File.open(path) do |file|
      [file.entries.map(&:name), file.entries.map { |entry| file.read(entry) },
       file.entries.map { |entry| [entry.size, entry.time.to_i, entry.file?] }]
    end
  end

  EXTRA_FIELD_CLASSES = proc { Zip::ExtraField::ID_MAP.values.map(&:name).sort }
end

Suma::ZipSeal.seal!

RSpec.describe Suma::ZipSeal do
  describe ".seal!" do
    it "is idempotent" do
      expect(described_class.seal!).to be(true)
    end
  end

  describe "inside a worker Ractor", if: RACTOR_WORKERS do
    it "writes and reads an archive like the main Ractor" do
      main_path = File.join(Dir.mktmpdir("suma-zip-seal-main-"), "x.gcr")
      worker_path = File.join(Dir.mktmpdir("suma-zip-seal-worker-"), "x.gcr")
      expected = SumaZipSealProbes::ARCHIVE.call(main_path)
      expect(in_ractor(worker_path,
                       &SumaZipSealProbes::ARCHIVE)).to eq(expected)
    end

    it "writes the same bytes as the main Ractor" do
      main_path = File.join(Dir.mktmpdir("suma-zip-seal-main-"), "x.gcr")
      worker_path = File.join(Dir.mktmpdir("suma-zip-seal-worker-"), "x.gcr")
      SumaZipSealProbes::ARCHIVE.call(main_path)
      SumaZipSealProbes::ARCHIVE.call(worker_path)
      expect(File.binread(worker_path)).to eq(File.binread(main_path))
    end

    it "reads the published extra-field table" do
      expect(in_ractor(&SumaZipSealProbes::EXTRA_FIELD_CLASSES))
        .to eq(SumaZipSealProbes::EXTRA_FIELD_CLASSES.call)
    end

    it "reads the published Singleton instances" do
      expect(in_ractor { Zip::NullCompressor.instance.class.name })
        .to eq("Zip::NullCompressor")
    end
  end
end
