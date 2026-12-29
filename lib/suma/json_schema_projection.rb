# frozen_string_literal: true

require "expressir"
# Expressir::SchemaManifest references Pathname without requiring it
# (expressir upstream gap); load it before any manifest parsing.
require "pathname"
require "json"

module Suma
  # S9 EXPRESS -> JSON Schema 2020-12 projection.
  #
  # One document per schema (or one combined corpus document embedding
  # each schema as a resource under its `$id`) with `$defs` for every
  # declared entity and type:
  #
  #   - entity                 -> object with explicit attribute properties,
  #                               `required` from non-OPTIONAL attributes,
  #                               supertypes via `allOf`
  #   - SELECT                 -> oneOf of branch `$ref`s
  #   - ENUMERATION            -> string with enum literals (source order)
  #   - defined simple type    -> alias schema (integer/number/string/
  #                               boolean; STRING width -> length bounds)
  #   - aggregate              -> array with items, bounds, uniqueItems
  #   - WHERE rules / remarks  -> description annotations (non-executable)
  #
  # Closed-world choice: JSON Schema's `additionalProperties` does not see
  # `allOf` properties, so entities extended by SUBTYPE OF stay open (a
  # closed base would reject subtype instances); leaf entities without
  # supertypes use `additionalProperties: false`, and leaf entities with
  # supertypes use `unevaluatedProperties: false`.
  #
  # References are local (`#/$defs/<name>`) or cross-schema through the
  # target document's `$id` (`<urn>:tech:<schema>#/$defs/<name>`).
  class JsonSchemaProjection
    SCHEMA_DIALECT = "https://json-schema.org/draft/2020-12/schema"
    DEFAULT_URN = "urn:suma"

    AGGREGATE_CLASSES = [
      Expressir::Model::DataTypes::List,
      Expressir::Model::DataTypes::Array,
      Expressir::Model::DataTypes::Set,
      Expressir::Model::DataTypes::Bag,
    ].freeze

    BUILTIN_SCHEMAS = {
      "INTEGER" => { "type" => "integer" }.freeze,
      "REAL" => { "type" => "number" }.freeze,
      "NUMBER" => { "type" => "number" }.freeze,
      "STRING" => { "type" => "string" }.freeze,
      "BOOLEAN" => { "type" => "boolean" }.freeze,
      "LOGICAL" => { "type" => "boolean" }.freeze,
      "BINARY" => {
        "type" => "string",
        "contentEncoding" => "base64",
      }.freeze,
      "GENERIC" => {}.freeze,
      "GENERIC_ENTITY" => { "type" => "object" }.freeze,
    }.freeze

    DATATYPE_SCHEMAS = {
      Expressir::Model::DataTypes::Integer => { "type" => "integer" }.freeze,
      Expressir::Model::DataTypes::Real => { "type" => "number" }.freeze,
      Expressir::Model::DataTypes::Number => { "type" => "number" }.freeze,
      Expressir::Model::DataTypes::Boolean => { "type" => "boolean" }.freeze,
      Expressir::Model::DataTypes::Logical => { "type" => "boolean" }.freeze,
      Expressir::Model::DataTypes::Generic => {}.freeze,
      Expressir::Model::DataTypes::GenericEntity =>
        { "type" => "object" }.freeze,
    }.freeze

    # @param manifest_file [String] schema manifest path
    # @param urn [String, nil] base URN before the :tech component
    #   (defaults to {DEFAULT_URN})
    def initialize(manifest_file, urn: nil)
      @manifest_file = File.expand_path(manifest_file)
      @urn = Urn.new(strip_tech(urn || DEFAULT_URN))
      load_corpus
    end

    # @return [Urn]
    attr_reader :urn

    # @return [Array<String>] schema ids in the manifest, sorted
    def schema_ids
      @schemas.values.map(&:id).sort
    end

    # Per-schema JSON Schema document.
    #
    # @param schema_id [String]
    # @return [Hash]
    def document(schema_id)
      schema_key = resolve_schema_key!(schema_id)
      schema = @schemas.fetch(schema_key)
      {
        "$schema" => SCHEMA_DIALECT,
        "$id" => @urn.for_schema(schema.id),
        "title" => schema.id,
        "$defs" => schema_definitions(schema_key),
      }
    end

    # Combined corpus document: each schema is an embedded schema
    # resource carrying its own `$id` and `$defs`, so cross-schema `$ref`s
    # resolve through `$id`.
    #
    # @return [Hash]
    def corpus_document
      {
        "$schema" => SCHEMA_DIALECT,
        "$id" => corpus_id,
        "title" => "EXPRESS corpus",
        "$defs" => corpus_resources,
      }
    end

    # Structural validation of the generated documents: identity/dialect,
    # every declared entity/type has a definition, no dangling
    # definitions, and every `$ref` resolves locally or through a known
    # corpus `$id`.
    #
    # @param schema_id [String, nil] validate one schema's document, or
    #   all schema documents plus the corpus document when nil
    # @return [Array<String>] problems (empty = valid)
    def validate(schema_id: nil)
      return validate_document(document(schema_id), schema_id: schema_id) if
        schema_id

      schema_ids.flat_map do |id|
        validate_document(document(id), schema_id: id)
      end + validate_document(corpus_document)
    end

    # Validate one document hash (per-schema document, or the combined
    # corpus document when +schema_id+ is nil).
    #
    # @param document [Hash]
    # @param schema_id [String, nil]
    # @return [Array<String>] problems (empty = valid)
    def validate_document(document, schema_id: nil)
      return ["document must be an object"] unless document.is_a?(Hash)

      if schema_id
        validate_schema_document(document, resolve_schema_key!(schema_id))
      else
        validate_root_document(document)
      end
    end

    private

    def strip_tech(urn)
      urn.to_s
        .delete_suffix(Urn::WILDCARD_SUFFIX)
        .delete_suffix(":#{Urn::TECH_COMPONENT}")
    end

    def normalize(id)
      id&.downcase
    end

    def corpus_id
      "#{@urn}:#{Urn::TECH_COMPONENT}"
    end

    def load_corpus
      @repositories = parse_manifest
      @schemas = index_schemas(@repositories)
      @graph = CorpusGraph.new(@repositories)
      @elements = index_elements
      @elements_by_name = index_elements_by_name
      @supertype_names = index_supertype_names
    end

    def parse_manifest
      manifest = Expressir::SchemaManifest.from_file(@manifest_file)
      manifest.schemas.map do |entry|
        Expressir::Express::Parser.from_file(entry.path.to_s)
      end
    end

    def index_schemas(repositories)
      repositories.each_with_object({}) do |repo, map|
        repo.schemas.each { |schema| map[normalize(schema.id)] = schema }
      end
    end

    def index_elements
      @schemas.each_with_object({}) do |(schema_key, schema), map|
        class_elements(schema).each do |element|
          map[[schema_key, normalize(element.id)]] = element
        end
      end
    end

    def class_elements(schema)
      Array(schema.children).select do |element|
        element.is_a?(Expressir::Model::Declarations::Entity) ||
          element.is_a?(Expressir::Model::Declarations::Type)
      end
    end

    def index_elements_by_name
      grouped = {}
      @elements.each do |(schema_key, _name_key), element|
        key = normalize(element.id)
        (grouped[key] ||= []) << [schema_key, element]
      end
      grouped.transform_values do |entries|
        entries.sort_by { |(key, element)| [key, element.id.downcase] }
      end
    end

    def index_supertype_names
      names = {}
      @schemas.each_value do |schema|
        class_elements(schema).each do |element|
          next unless entity?(element)

          subtype_ref_ids(element).each { |name| names[normalize(name)] = true }
        end
      end
      names
    end

    def entity?(element)
      element.is_a?(Expressir::Model::Declarations::Entity)
    end

    def resolve_schema_key!(schema_id)
      key = look_up_schema_key(schema_id)
      raise ArgumentError, "unknown schema: #{schema_id}" unless key

      key
    end

    def look_up_schema_key(schema_id)
      key = normalize(schema_id)
      key if @schemas.key?(key)
    end

    def schema_definitions(schema_key)
      definitions = {}
      class_elements(@schemas.fetch(schema_key)).each do |element|
        definitions[element.id] = element_definition(schema_key, element)
      end
      definitions.keys.sort.to_h { |name| [name, definitions[name]] }
    end

    def element_definition(schema_key, element)
      if entity?(element)
        entity_definition(schema_key, element)
      else
        type_definition(schema_key, element)
      end
    end

    def entity_definition(schema_key, entity)
      definition = { "type" => "object" }
      add_entity_properties(definition, schema_key, entity)
      add_entity_supertypes(definition, schema_key, entity)
      apply_closed_world(definition, entity)
      annotate(definition, entity)
    end

    def add_entity_properties(definition, schema_key, entity)
      properties = entity_properties(schema_key, entity)
      definition["properties"] = properties unless properties.empty?
      required = entity_required(entity)
      definition["required"] = required unless required.empty?
    end

    def add_entity_supertypes(definition, schema_key, entity)
      refs = supertype_refs(schema_key, entity)
      definition["allOf"] = refs unless refs.empty?
    end

    def type_definition(schema_key, type)
      annotate(datatype_schema(type.underlying_type, schema_key), type)
    end

    def entity_properties(schema_key, entity)
      properties = {}
      Array(entity.attributes).each do |attribute|
        next unless explicit_attribute?(attribute)

        properties[attribute.id] = annotate(
          datatype_schema(attribute.type, schema_key), attribute
        )
      end
      properties.keys.sort.to_h { |name| [name, properties[name]] }
    end

    def explicit_attribute?(attribute)
      attribute.kind.to_s.upcase == "EXPLICIT"
    end

    def entity_required(entity)
      Array(entity.attributes).filter_map do |attribute|
        attribute.id if required_attribute?(attribute)
      end.sort
    end

    def required_attribute?(attribute)
      explicit_attribute?(attribute) && attribute.optional != true
    end

    def supertype_refs(schema_key, entity)
      refs = subtype_ref_ids(entity).map do |name|
        reference_for(schema_key, name) || { "$ref" => "#/$defs/#{name}" }
      end
      refs.uniq.sort_by { |ref| ref["$ref"] }
    end

    def subtype_ref_ids(entity)
      Array(entity.subtype_of).filter_map do |ref|
        ref.id if ref.is_a?(Expressir::Model::References::SimpleReference) &&
          ref.id
      end
    end

    # Entities extended by SUBTYPE OF stay open (a closed base would
    # reject subtype properties through allOf); leaf entities close the
    # world, through additionalProperties when standalone and
    # unevaluatedProperties when they also compose supertypes via allOf.
    def apply_closed_world(definition, entity)
      return if @supertype_names.key?(normalize(entity.id))

      keyword = if subtype_ref_ids(entity).any?
                  "unevaluatedProperties"
                else
                  "additionalProperties"
                end
      definition[keyword] = false
    end

    def annotate(schema, element)
      text = description_text(element)
      return schema if text.empty?

      merged = join_description(schema["description"], text)
      schema.merge("description" => merged)
    end

    def join_description(existing, text)
      existing && !existing.empty? ? "#{existing}\n#{text}" : text
    end

    def description_text(element)
      lines = Array(element.remarks).map { |remark| remark.to_s.strip }
      lines.concat(where_rule_lines(element))
      lines.reject(&:empty?).join("\n")
    end

    def where_rule_lines(element)
      return [] unless rule_bearing_element?(element)

      Array(element.where_rules).map do |rule|
        "WHERE #{rule.source.to_s.strip}"
      end
    end

    def rule_bearing_element?(element)
      entity?(element) || element.is_a?(Expressir::Model::Declarations::Type)
    end

    def datatype_schema(node, schema_key)
      return reference_schema(node.id, schema_key) if simple_reference?(node)

      structured_schema(node, schema_key) || scalar_schema(node)
    end

    def simple_reference?(node)
      node.is_a?(Expressir::Model::References::SimpleReference) &&
        !node.id.nil?
    end

    def structured_schema(node, schema_key)
      case node
      when Expressir::Model::DataTypes::Select
        select_schema(node, schema_key)
      when Expressir::Model::DataTypes::Enumeration
        enumeration_schema(node)
      when *AGGREGATE_CLASSES
        aggregate_schema(node, schema_key)
      end
    end

    def scalar_schema(node)
      case node
      when Expressir::Model::DataTypes::String then string_schema(node)
      when Expressir::Model::DataTypes::Binary then binary_schema(node)
      else builtin_datatype_schema(node)
      end
    end

    def builtin_datatype_schema(node)
      template = DATATYPE_SCHEMAS[node.class]
      template ? template.dup : {}
    end

    def reference_schema(name, schema_key)
      reference_for(schema_key, name) ||
        builtin_schema(name) ||
        { "$ref" => "#/$defs/#{name}" }
    end

    def builtin_schema(name)
      template = BUILTIN_SCHEMAS[name.to_s.upcase]
      template&.dup
    end

    def reference_for(schema_key, name)
      target = resolve_declaration(schema_key, name)
      return nil unless target

      target_schema_key, element = target
      { "$ref" => reference_pointer(schema_key, target_schema_key, element) }
    end

    def reference_pointer(source_key, target_key, element)
      return "#/$defs/#{element.id}" if target_key == source_key

      "#{@urn.for_schema(@schemas[target_key].id)}#/$defs/#{element.id}"
    end

    def resolve_declaration(schema_key, name)
      key = normalize(name)
      local = @elements[[schema_key, key]]
      return [schema_key, local] if local

      candidates = @elements_by_name[key] || []
      return nil if candidates.empty?

      candidates.find do |(target_key, _)|
        reachable_from?(schema_key, target_key)
      end || candidates.first
    end

    def reachable_from?(schema_key, target_key)
      return true if schema_key == target_key

      reachable_keys(schema_key).include?(target_key)
    end

    def reachable_keys(schema_key)
      @reachable_keys ||= {}
      @reachable_keys[schema_key] ||=
        [schema_key, *@graph.dependency_closure(schema_key)]
    end

    def select_schema(select, schema_key)
      branches = Array(select.items).map do |item|
        datatype_schema(item, schema_key)
      end
      { "oneOf" => branches.uniq.sort_by { |branch| branch_sort_key(branch) } }
    end

    def branch_sort_key(branch)
      JSON.generate(CanonicalJson.canonicalize(branch))
    end

    def enumeration_schema(enum)
      { "type" => "string", "enum" => Array(enum.items).map(&:id) }
    end

    def string_schema(node)
      schema = { "type" => "string" }
      width = integer_literal(node.width)
      return schema unless width

      schema["minLength"] = width if node.fixed == true
      schema["maxLength"] = width
      schema
    end

    def binary_schema(node)
      schema = {
        "type" => "string",
        "contentEncoding" => "base64",
        "description" => "EXPRESS BINARY",
      }
      width = integer_literal(node.width)
      return schema unless width

      schema.merge("description" => "EXPRESS BINARY(#{width})")
    end

    def aggregate_schema(node, schema_key)
      schema = {
        "type" => "array",
        "items" => datatype_schema(node.base_type, schema_key),
      }
      apply_bounds(schema, node)
      schema["uniqueItems"] = true if unique_aggregate?(node)
      schema
    end

    def apply_bounds(schema, node)
      low = integer_literal(node.bound1)
      high = integer_literal(node.bound2)
      if node.is_a?(Expressir::Model::DataTypes::Array)
        apply_array_bounds(schema, low, high)
      else
        apply_length_limits(schema, low, high)
      end
    end

    def apply_array_bounds(schema, low, high)
      return apply_length_limits(schema, low, high) unless low && high

      length = high - low + 1
      schema["minItems"] = length
      schema["maxItems"] = length
    end

    def apply_length_limits(schema, low, high)
      schema["minItems"] = low unless low.nil?
      schema["maxItems"] = high unless high.nil?
    end

    def unique_aggregate?(node)
      case node
      when Expressir::Model::DataTypes::Set then true
      when Expressir::Model::DataTypes::List,
           Expressir::Model::DataTypes::Array
        node.unique == true
      else false
      end
    end

    def integer_literal(value)
      case value
      when Integer then value
      when Expressir::Model::Literals::Integer
        Integer(value.value, exception: false)
      end
    end

    def corpus_resources
      schema_ids.to_h do |schema_id|
        [schema_id, {
          "$id" => @urn.for_schema(schema_id),
          "$defs" => schema_definitions(resolve_schema_key!(schema_id)),
        }]
      end
    end

    def validate_root_document(document)
      schema_key = schema_key_for_urn(document["$id"])
      if schema_key
        validate_schema_document(document, schema_key)
      else
        validate_corpus_document(document)
      end
    end

    def schema_key_for_urn(urn_id)
      corpus_id_to_schema_key[urn_id]
    end

    def corpus_id_to_schema_key
      @corpus_id_to_schema_key ||= schema_ids.to_h do |id|
        [@urn.for_schema(id), normalize(id)]
      end
    end

    def validate_schema_document(document, schema_key)
      problems = []
      schema_id = @schemas.fetch(schema_key).id
      check_identity(document, @urn.for_schema(schema_id), problems)
      defs = document["$defs"]
      return problems + ["#{schema_id}: $defs must be an object"] unless
        defs.is_a?(Hash)

      problems.concat(definition_coverage_problems(defs, schema_key))
      problems + reference_problems(document, defs)
    end

    def validate_corpus_document(document)
      problems = []
      check_identity(document, corpus_id, problems)
      defs = document["$defs"]
      return problems + ["corpus: $defs must be an object"] unless
        defs.is_a?(Hash)

      problems.concat(corpus_coverage_problems(defs))
      defs.each do |schema_id, resource|
        problems.concat(validate_resource(schema_id, resource))
      end
      problems
    end

    def validate_resource(schema_id, resource)
      schema_key = look_up_schema_key(schema_id)
      return [] unless schema_key
      return ["#{schema_id}: resource must be an object"] unless
        resource.is_a?(Hash)

      resource_problems(schema_id, schema_key, resource)
    end

    def resource_problems(schema_id, schema_key, resource)
      problems = []
      check_identity(resource, @urn.for_schema(schema_id), problems,
                     dialect: false)
      defs = resource["$defs"]
      return problems + ["#{schema_id}: $defs must be an object"] unless
        defs.is_a?(Hash)

      problems.concat(definition_coverage_problems(defs, schema_key))
      problems + reference_problems(resource, defs)
    end

    def check_identity(document, expected_id, problems, dialect: true)
      if dialect && document["$schema"] != SCHEMA_DIALECT
        problems << "$schema must be #{SCHEMA_DIALECT}"
      end
      return if document["$id"] == expected_id

      problems << "$id must be #{expected_id}, got #{document['$id'].inspect}"
    end

    def corpus_coverage_problems(defs)
      problems = []
      schema_ids.each do |schema_id|
        next if defs.key?(schema_id)

        problems << "missing schema definition: #{schema_id}"
      end
      (defs.keys - schema_ids).sort.each do |schema_id|
        problems << "dangling schema definition: #{schema_id}"
      end
      problems
    end

    def definition_coverage_problems(defs, schema_key)
      schema_id = @schemas.fetch(schema_key).id
      expected = declared_elements(schema_key)
      missing_definition_problems(schema_id, defs, expected) +
        dangling_definition_problems(schema_id, defs, expected)
    end

    def missing_definition_problems(schema_id, defs, expected)
      expected.filter_map do |name, kind|
        next if defs.key?(name)

        "#{schema_id}: missing #{kind} definition: #{name}"
      end
    end

    def dangling_definition_problems(schema_id, defs, expected)
      (defs.keys - expected.keys).sort.map do |name|
        "#{schema_id}: dangling definition: #{name}"
      end
    end

    def declared_elements(schema_key)
      class_elements(@schemas.fetch(schema_key)).to_h do |element|
        [element.id, element_kind(element)]
      end
    end

    def element_kind(element)
      entity?(element) ? "entity" : "type"
    end

    def reference_problems(document, local_defs)
      problems = []
      walk_refs(document) do |ref|
        problem = reference_problem(ref, local_defs)
        problems << problem if problem
      end
      problems
    end

    def walk_refs(node, &block)
      case node
      when Hash
        yield node["$ref"] if node.key?("$ref")
        node.each_value { |value| walk_refs(value, &block) }
      when Array
        node.each { |value| walk_refs(value, &block) }
      end
    end

    def reference_problem(ref, local_defs)
      return nil unless ref.is_a?(String)
      return local_ref_problem(ref, local_defs) if ref.start_with?("#/")

      external_ref_problem(ref)
    end

    def local_ref_problem(ref, local_defs)
      name = local_ref_name(ref)
      return nil if name && local_defs.is_a?(Hash) && local_defs.key?(name)

      "unresolved $ref #{ref}: no local definition #{name || ref}"
    end

    def local_ref_name(ref)
      prefix = "#/$defs/"
      return nil unless ref.start_with?(prefix)

      unescape_pointer(ref.delete_prefix(prefix))
    end

    def unescape_pointer(value)
      value.gsub("~1", "/").gsub("~0", "~")
    end

    def external_ref_problem(ref)
      match = %r{\A(.+)#/\$defs/(.+)\z}.match(ref)
      return "unresolved $ref #{ref}: unsupported reference form" unless match

      base_id = match[1]
      name = match[2]
      schema_key = corpus_id_to_schema_key[base_id]
      return "unresolved $ref #{ref}: unknown schema $id #{base_id}" unless
        schema_key
      return nil if declared_elements(schema_key).key?(name)

      "unresolved $ref #{ref}: no definition #{name} in #{base_id}"
    end
  end
end
