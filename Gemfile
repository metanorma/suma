# frozen_string_literal: true

source "https://rubygems.org"

gemspec

gem "canon"
gem "metanorma-iso", github: "metanorma/metanorma-iso", branch: "main"
# Worker-Ractor parsing (Context architecture, warm_for_ractors!, a
# Ractor-safe native core) landed on expressir main after 2.5.31
# (lutaml/expressir#924); the pin rides it until that release ships, then
# drops back to the gemspec's released expressir.
gem "expressir", github: "lutaml/expressir", branch: "main"
gem "nokogiri"
gem "openssl", "~> 3.0"
gem "rake"
gem "rspec"
gem "rubocop"
gem "rubocop-performance"
gem "rubocop-rake"
gem "rubocop-rspec"
gem "sassc-embedded", "~> 1.0"
