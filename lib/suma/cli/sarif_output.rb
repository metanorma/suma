# frozen_string_literal: true

require "fileutils"

module Suma
  module Cli
    # Shared writer for --sarif targets: "-" writes the deterministic
    # SARIF log to stdout; any other target is a file path (parent
    # directories created on demand).
    module SarifOutput
      module_function

      def write(target, results)
        json = Diagnostics::Sarif.serialize(results)
        return $stdout.write(json) if target == "-"

        path = File.expand_path(target)
        FileUtils.mkdir_p(File.dirname(path))
        File.write(path, json)
      end
    end
  end
end
