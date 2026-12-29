# frozen_string_literal: true

module Suma
  module Cli
    autoload :Core, "suma/cli/core"
    autoload :ArtifactServerCli, "suma/cli/artifact_server_cli"
    autoload :Build,            "suma/cli/build"
    autoload :CheckSvgQuality,  "suma/cli/check_svg_quality"
    autoload :Compare,          "suma/cli/compare"
    autoload :ConvertJsdai,     "suma/cli/convert_jsdai"
    autoload :Export,           "suma/cli/export"
    autoload :ExtractTerms,     "suma/cli/extract_terms"
    autoload :GenerateRegister, "suma/cli/generate_register"
    autoload :GenerateSchemas,  "suma/cli/generate_schemas"
    autoload :Delivery, "suma/cli/delivery"
    autoload :IngestTranslations, "suma/cli/ingest_translations"
    autoload :Mcp,              "suma/cli/mcp"
    autoload :PackageGcr,       "suma/cli/package_gcr"
    autoload :Query,            "suma/cli/query"
    autoload :Reformat,         "suma/cli/reformat"
    autoload :SarifOutput,      "suma/cli/sarif_output"
    autoload :Resolve,          "suma/cli/resolve"
    autoload :Validate,         "suma/cli/validate"
    autoload :ValidateLinks,    "suma/cli/validate_links"
  end
end
