# frozen_string_literal: true

require "expressir"
# Expressir::SchemaManifest references Pathname without requiring it
# (expressir upstream gap); load it before any manifest parsing.
require "pathname"

module Suma
  # S7 corpus query: a read-only, CLI-agnostic question surface over a
  # schema manifest.
  #
  # One instance parses the manifest's schemas once (repositories are
  # shared with {CorpusGraph}) and answers five questions:
  #
  # - {#entity}  — declaration detail for one entity
  # - {#usages}  — declaration sites referencing a name across the corpus
  # - {#schema}  — interface, closure and dependent summary of one schema
  # - {#path}    — shortest directed interface path between two schemas
  # - {#search}  — case-insensitive name search over declared elements
  #
  # Results are plain string-keyed data (the CLI adapter adds presentation
  # and formatting); failures raise {NotFoundError} (unknown schema,
  # element, name, or disconnected path) or {UsageError} (malformed
  # arguments, unknown kind, invalid pattern).
  class Query
    class NotFoundError < Error; end
    class UsageError < Error; end

    # One declared element of one schema.
    Declaration = Struct.new(:schema, :element, :kind, keyword_init: true)

    # One reference site: +member+ names the attribute/item/parameter
    # within the owning declaration, when applicable.
    Usage = Struct.new(:schema, :owner_kind, :owner, :kind, :member,
                       keyword_init: true)

    SEARCH_KINDS = %w[
      entity type function procedure rule constant
      subtype-constraint enumeration-item remark-item
    ].freeze

    AGGREGATE_TYPES = [
      Expressir::Model::DataTypes::List,
      Expressir::Model::DataTypes::Array,
      Expressir::Model::DataTypes::Set,
      Expressir::Model::DataTypes::Bag,
    ].freeze

    # Predicates shared by supertype resolution and the usage index.
    module References
      module_function

      def simple_reference?(node)
        node.is_a?(Expressir::Model::References::SimpleReference) &&
          !node.id.nil?
      end

      def subtype_ref_ids(entity)
        Array(entity.subtype_of).filter_map do |ref|
          ref.id if simple_reference?(ref)
        end
      end
    end

    # Builds the reference-site index behind {Query#usages}: walks every
    # declaration's type, supertype, constraint, parameter, variable and
    # interface positions, resolving interface renames back to the
    # original declaration name.
    class UsageIndex
      # Attributes that hold resolved links rather than syntactic children.
      # Traversing them would walk the resolved graph (and its cycles).
      RESOLUTION_LINK_ATTRIBUTES = %i[ref entity].freeze

      Context = Struct.new(:schema, :owner_kind, :owner, keyword_init: true)

      def initialize(schemas, declarations, renames_by_schema)
        @schemas = schemas
        @declarations = declarations
        @renames_by_schema = renames_by_schema
        @index = Hash.new { |hash, key| hash[key] = [] }
      end

      def build
        @declarations.each_value { |decls| collect_declarations(decls) }
        @schemas.each { |schema| collect_interfaces(schema) }
        self
      end

      def collect_declarations(declarations)
        collect_entities(declarations)
        collect_types(declarations)
        collect_constraints(declarations)
        collect_constants(declarations)
        collect_functions(declarations)
        collect_rules(declarations)
      end

      def records(key)
        (@index[key] || []).uniq.sort_by { |usage| usage_sort_key(usage) }
      end

      private

      def usage_sort_key(usage)
        [usage.schema.downcase, usage.owner_kind, usage.owner.downcase,
         usage.kind, usage.member.to_s.downcase]
      end

      def collect_entities(declarations)
        declarations.each { |d| collect_entity(d) if d.kind == "entity" }
      end

      def collect_types(declarations)
        declarations.each { |d| collect_type_decl(d) if d.kind == "type" }
      end

      def collect_constraints(declarations)
        declarations.each do |d|
          collect_subtype_constraint(d) if d.kind == "subtype-constraint"
        end
      end

      def collect_constants(declarations)
        declarations.each { |d| collect_constant(d) if d.kind == "constant" }
      end

      def collect_functions(declarations)
        declarations.each { |d| collect_function(d) if d.kind == "function" }
      end

      def collect_rules(declarations)
        declarations.each { |d| collect_rule(d) if d.kind == "rule" }
      end

      def context_for(schema, owner_kind, owner)
        Context.new(schema: schema, owner_kind: owner_kind, owner: owner)
      end

      def collect_entity(declaration)
        entity = declaration.element
        context = context_for(declaration.schema, "entity", entity.id)
        Array(entity.attributes).each do |attribute|
          collect_type(context, attribute.type, "attribute", attribute.id)
        end
        collect_supertype_of(context, entity)
        collect_expression_refs(context, entity.supertype_expression,
                                "supertype")
      end

      def collect_supertype_of(context, entity)
        References.subtype_ref_ids(entity).each do |name|
          record(context, name, "subtype_of")
        end
      end

      def collect_type_decl(declaration)
        type = declaration.element
        context = context_for(declaration.schema, "type", type.id)
        collect_type(context, type.underlying_type, "underlying")
      end

      def collect_subtype_constraint(declaration)
        constraint = declaration.element
        context = context_for(declaration.schema, "subtype-constraint",
                              constraint.id)
        collect_constraint_targets(context, constraint)
        collect_expression_refs(context, constraint.supertype_expression,
                                "subtype_constraint", member: "supertype")
      end

      def collect_constraint_targets(context, constraint)
        record_constraint_ref(context, constraint.applies_to, "applies_to")
        Array(constraint.total_over).each do |ref|
          record_constraint_ref(context, ref, "total_over")
        end
      end

      def record_constraint_ref(context, ref, member)
        return unless References.simple_reference?(ref)

        record(context, ref.id, "subtype_constraint", member: member)
      end

      def collect_constant(declaration)
        constant = declaration.element
        context = context_for(declaration.schema, "constant", constant.id)
        collect_type(context, constant.type, "constant")
      end

      def collect_function(declaration)
        function = declaration.element
        context = context_for(declaration.schema, "function", function.id)
        Array(function.parameters).each do |parameter|
          collect_type(context, parameter.type, "parameter", parameter.id)
        end
        collect_return_type(context, function)
      end

      def collect_return_type(context, function)
        return unless function.return_type

        collect_type(context, function.return_type, "return")
      end

      def collect_rule(declaration)
        rule = declaration.element
        context = context_for(declaration.schema, "rule", rule.id)
        collect_rule_applies_to(context, rule)
        Array(rule.variables).each do |variable|
          collect_type(context, variable.type, "variable", variable.id)
        end
      end

      def collect_rule_applies_to(context, rule)
        Array(rule.applies_to).each do |ref|
          next unless References.simple_reference?(ref)

          record(context, ref.id, "rule_applies_to")
        end
      end

      def collect_type(context, node, kind, member = nil)
        case node
        when Expressir::Model::References::SimpleReference
          record(context, node.id, kind, member: member)
        when Expressir::Model::DataTypes::Select
          collect_select_items(context, node, member)
        when *AGGREGATE_TYPES
          collect_type(context, node.base_type, "aggregate", member)
        end
      end

      def collect_select_items(context, select, member)
        Array(select.items).each do |item|
          collect_type(context, item, "select", member)
        end
      end

      def collect_interfaces(schema)
        context = context_for(schema, "schema", schema.id)
        interface_items(schema).each do |item|
          add_interface_usage(context, item)
        end
      end

      def interface_items(schema)
        Array(schema.interfaces).flat_map { |i| Array(i.items) }
      end

      def add_interface_usage(context, item)
        ref_id = item.ref&.id
        visible = item.id || ref_id
        record(context, ref_id || visible, "interface", member: visible)
      end

      def record(context, target_name, kind, member: nil)
        return if target_name.nil? || target_name.empty?

        resolved = resolve_usage_target(context, target_name)
        @index[resolved.downcase] << Usage.new(
          schema: context.schema.id, owner_kind: context.owner_kind,
          owner: context.owner, kind: kind, member: member
        )
      end

      def resolve_usage_target(context, target_name)
        renames = @renames_by_schema[context.schema.id.downcase] || {}
        renames.fetch(target_name.downcase, target_name)
      end

      def collect_expression_refs(context, expression, kind, member: nil)
        expression_reference_ids(expression).each do |id|
          record(context, id, kind, member: member)
        end
      end

      def expression_reference_ids(expression)
        ids = []
        walk_model(expression) do |node|
          ids << node.id if References.simple_reference?(node)
        end
        ids
      end

      # Depth-first walk over the syntactic tree of a model element.
      # Expressir only implements `children` on some classes, so traversal
      # goes through the lutaml attribute definitions. The model graph has
      # reference cycles, so visited nodes are tracked by identity.
      def walk_model(node, seen = {}.compare_by_identity, &block)
        return unless node.is_a?(Expressir::Model::ModelElement)
        return if seen.key?(node)

        seen[node] = true
        yield node
        each_model_child(node) { |child| walk_model(child, seen, &block) }
      end

      def each_model_child(node)
        node.class.attributes.each_key do |name|
          model_children(node, name).each do |child|
            yield child if child.is_a?(Expressir::Model::ModelElement)
          end
        end
      end

      def model_children(node, name)
        return [] if RESOLUTION_LINK_ATTRIBUTES.include?(name)

        value = read_model_attribute(node, name)
        value.is_a?(Array) ? value : [value]
      end

      def read_model_attribute(node, name)
        node.public_send(name)
      rescue StandardError
        nil
      end
    end

    attr_reader :manifest_file

    # @param manifest_file [String] schema manifest path
    # @param urn [String, nil] corpus URN base; enables URN output and
    #   URN-form input to {#entity}
    def initialize(manifest_file:, urn: nil)
      @manifest_file = File.expand_path(manifest_file)
      @urn = urn && Urn.new(urn)
      @urn_base = @urn&.to_s
      load_corpus
    end

    # Declared schema ids in deterministic (case-insensitive) order.
    #
    # @return [Array<String>]
    def schema_ids
      @schemas.map(&:id).sort_by(&:downcase)
    end

    # Every declared element, optionally filtered by kind, in the same
    # deterministic order as {#search}.
    #
    # @param kind [String, nil]
    # @return [Array<Hash>]
    # @raise [UsageError] unknown kind
    def elements(kind: nil)
      validate_search_kind!(kind)
      elements = @declarations.each_value.flat_map do |declarations|
        declarations.filter_map do |declaration|
          element_match(declaration, kind)
        end
      end
      elements.sort_by { |match| match_sort_key(match) }
    end

    # Entity detail: kind, owning schema, source file, URN (when a URN
    # base was supplied), supertypes (direct + transitive), subtypes,
    # attributes, where rules, and the owning schema's interface edges.
    #
    # @param ref [String] +SCHEMA.ENTITY+, or +<urn>:tech:<schema>.<entity>+
    #   when a URN base was supplied
    # @return [Hash]
    # @raise [NotFoundError, UsageError]
    def entity(ref)
      schema, entity_id = resolve_entity_reference(ref)
      declaration = find_declaration(schema, entity_id, "entity")
      unless declaration
        raise NotFoundError, "entity not found: #{schema.id}.#{entity_id}"
      end

      entity_payload(schema, declaration.element)
    end

    # Reference sites of +name+ across the corpus, grouped by schema and
    # owner. +name+ must be a declared element of some schema.
    #
    # @param name [String]
    # @return [Hash]
    # @raise [NotFoundError]
    def usages(name)
      records = usage_records!(name)
      {
        "kind" => "usages",
        "name" => name.to_s,
        "total" => records.length,
        "schemas" => grouped_usages(records),
      }
    end

    # Schema record: identity, element counts per kind, direct interface
    # targets with kinds/items, dependency closure, transitive dependents.
    #
    # @param schema_id [String]
    # @return [Hash]
    # @raise [NotFoundError]
    def schema(schema_id)
      schema = find_schema!(schema_id)
      payload = schema_payload(schema)
      with_urn(payload, urn_for_schema(schema))
    end

    # Shortest directed path over the interface graph from +from+ to +to+.
    #
    # @param from [String] source schema id
    # @param to [String] target schema id
    # @return [Hash]
    # @raise [NotFoundError] unknown schema or disconnected pair
    def path(from, to)
      source = find_schema!(from)
      target = find_schema!(to)
      chain = path_chain!(source, target)
      {
        "kind" => "path", "from" => source.id, "to" => target.id,
        "path" => chain, "length" => chain.length - 1
      }
    end

    def path_chain!(source, target)
      shortest_path(source.id, target.id) || raise(
        NotFoundError, "no interface path from #{source.id} to #{target.id}"
      )
    end

    # Declared element names matching +pattern+: case-insensitive
    # substring, or a case-insensitive regular expression with +regex: true+.
    #
    # @param pattern [String]
    # @param kind [String, nil] restrict to one declaration kind
    # @param regex [Boolean]
    # @return [Hash]
    # @raise [UsageError] empty pattern, unknown kind, invalid regex
    def search(pattern, kind: nil, regex: false)
      source = validate_pattern!(pattern)
      validate_search_kind!(kind)
      matches = collect_matches(build_matcher(source, regex), kind)
      search_payload(source, regex, kind, matches)
    end

    def search_payload(pattern, regex, kind, matches)
      {
        "kind" => "search",
        "pattern" => pattern,
        "regex" => regex == true,
        "filter" => kind,
        "total" => matches.length,
        "matches" => matches,
      }
    end

    private

    def load_corpus
      @repositories = parse_manifest
      @schemas = @repositories.flat_map(&:schemas)
      @schemas_by_key = @schemas.to_h do |schema|
        [schema.id.downcase, schema]
      end
      @graph = CorpusGraph.new(@repositories)
      build_declaration_index
      build_rename_index
    end

    def parse_manifest
      manifest = Expressir::SchemaManifest.from_file(@manifest_file)
      manifest.schemas.map do |entry|
        Expressir::Express::Parser.from_file(entry.path.to_s)
      end
    end

    def build_declaration_index
      @declarations = Hash.new { |hash, key| hash[key] = [] }
      @schemas.each { |schema| index_schema_declarations(schema) }
    end

    def index_schema_declarations(schema)
      kinds = declaration_kinds(schema)
      Array(schema.children).each do |element|
        kind = element.id && kinds[element.id.downcase]
        index_declaration(schema, element, kind) if kind
      end
    end

    def index_declaration(schema, element, kind)
      @declarations[element.id.downcase] << Declaration.new(
        schema: schema, element: element, kind: kind,
      )
    end

    def declaration_kinds(schema)
      @graph.schema_elements(schema.id).to_h do |record|
        [record.id.downcase, record.kind]
      end
    end

    # Visible interface aliases: schema key => (visible name downcase =>
    # original declared name). A syntactic reference through a rename is
    # a usage of the original declaration.
    def build_rename_index
      @renames_by_schema = @schemas.to_h do |schema|
        [schema.id.downcase, schema_renames(schema)]
      end
    end

    def schema_renames(schema)
      schema_interface_items(schema).each_with_object({}) do |item, renames|
        collect_rename(renames, item)
      end
    end

    def schema_interface_items(schema)
      Array(schema.interfaces).flat_map { |interface| Array(interface.items) }
    end

    def collect_rename(renames, item)
      original = item.ref&.id
      visible = item.id
      return unless original && visible && !visible.casecmp?(original)

      renames[visible.downcase] ||= original
    end

    def resolve_entity_reference(ref)
      value = ref.to_s
      if value.include?(":")
        resolve_urn_reference(value)
      else
        resolve_qualified_reference(value)
      end
    end

    def resolve_urn_reference(value)
      raise UsageError, "URN input requires --urn: #{value}" unless @urn_base

      leaf = urn_leaf!(value)
      schema_id, entity_id = split_entity_ref!(leaf, value)
      [find_schema!(schema_id), entity_id]
    end

    def urn_leaf!(value)
      prefix = "#{@urn_base}:tech:"
      unless value.start_with?(prefix)
        raise NotFoundError,
              "URN does not match URN base #{@urn_base}: #{value}"
      end

      value.delete_prefix(prefix)
    end

    def resolve_qualified_reference(value)
      schema_id, entity_id = split_entity_ref!(value, value)
      [find_schema!(schema_id), entity_id]
    end

    def split_entity_ref!(leaf, original)
      schema_id, entity_id = leaf.split(".", 2)
      return [schema_id, entity_id] if present_ref_parts?(schema_id, entity_id)

      raise UsageError,
            "expected SCHEMA.ENTITY or a tech URN, got: #{original}"
    end

    def present_ref_parts?(schema_id, entity_id)
      !schema_id.to_s.empty? && !entity_id.to_s.empty?
    end

    def find_schema!(schema_id)
      schema = @schemas_by_key[schema_id.to_s.downcase]
      raise NotFoundError, "schema not found: #{schema_id}" unless schema

      schema
    end

    def find_declaration(schema, element_id, kind = nil)
      declarations = @declarations[element_id.downcase] || []
      declarations.find do |declaration|
        declaration.schema.id.downcase == schema.id.downcase &&
          (kind.nil? || declaration.kind == kind)
      end
    end

    def entity_payload(schema, entity)
      payload = entity_identity_payload(schema, entity)
        .merge(entity_body_payload(schema, entity))
      with_urn(payload, urn_for_entity(schema, entity))
    end

    def entity_identity_payload(schema, entity)
      {
        "kind" => "entity",
        "schema" => schema.id,
        "id" => entity.id,
        "abstract" => entity.abstract == true,
        "source" => relative_source(schema),
        "supertypes" => supertype_payload(schema, entity),
        "subtypes" => subtype_names(schema, entity),
      }
    end

    def entity_body_payload(schema, entity)
      {
        "attributes" => Array(entity.attributes).map do |attribute|
          attribute_payload(attribute)
        end,
        "where_rules" => where_rule_payloads(entity),
        "interfaces" => interface_payloads(schema),
      }
    end

    def attribute_payload(attribute)
      payload = {
        "id" => attribute.id,
        "attribute_kind" => attribute.kind,
        "optional" => attribute.optional == true,
        "type" => attribute.type&.source,
      }
      expression = attribute.expression&.source
      expression ? payload.merge("expression" => expression) : payload
    end

    def where_rule_payloads(entity)
      Array(entity.where_rules).map do |rule|
        {
          "id" => rule.id,
          "expression" => rule.expression&.source,
        }
      end
    end

    def supertype_payload(schema, entity)
      direct = References.subtype_ref_ids(entity).uniq
      {
        "direct" => direct.sort_by(&:downcase),
        "transitive" => transitive_supertypes(schema, entity),
      }
    end

    # Walk the subtype chain across schemas: Expressir's own
    # +supertype_closure+ does not resolve cross-schema parents, but each
    # name resolves against the schema that declares the referencing
    # entity (and its interface visibility).
    def transitive_supertypes(schema, entity)
      queue = References.subtype_ref_ids(entity).map do |name|
        [name, schema]
      end
      walk_supertypes(queue).sort_by(&:downcase)
    end

    def walk_supertypes(queue)
      seen = {}
      names = []
      visit_supertype(queue, seen, names) until queue.empty?
      names
    end

    def visit_supertype(queue, seen, names)
      name, scope = queue.shift
      key = name.downcase
      return if seen[key]

      seen[key] = true
      names << name
      enqueue_parent_supertypes(queue, scope, name)
    end

    def enqueue_parent_supertypes(queue, scope, name)
      declaration = resolve_entity_declaration(scope, name)
      return unless declaration

      References.subtype_ref_ids(declaration.element).each do |parent|
        queue << [parent, declaration.schema]
      end
    end

    def resolve_entity_declaration(schema, name)
      declarations = @declarations[name.downcase] || []
      local = local_declaration(declarations, schema)
      return local if entity_declaration?(local)
      return nil if local
      return nil unless @graph.element_visible?(schema.id, name)

      declarations.find { |declaration| declaration.kind == "entity" }
    end

    def entity_declaration?(declaration)
      declaration && declaration.kind == "entity"
    end

    def local_declaration(declarations, schema)
      key = schema.id.downcase
      declarations.find do |declaration|
        declaration.schema.id.downcase == key
      end
    end

    def subtype_names(schema, entity)
      names = @declarations.values.flatten.filter_map do |declaration|
        subtype_entry(declaration, schema, entity)
      end
      names.uniq.sort_by(&:downcase)
    end

    def subtype_entry(declaration, schema, entity)
      return nil unless subtype_declaration?(declaration, schema, entity)

      "#{declaration.schema.id}.#{declaration.element.id}"
    end

    def subtype_declaration?(declaration, schema, entity)
      return false unless declaration.kind == "entity"
      return false unless references_entity?(declaration.element, entity.id)

      provider = resolve_entity_declaration(declaration.schema, entity.id)
      provider && provider.schema.id.downcase == schema.id.downcase
    end

    def references_entity?(element, name)
      key = name.downcase
      References.subtype_ref_ids(element).any? do |ref|
        ref.downcase == key
      end
    end

    def interface_payloads(schema)
      payloads = @graph.interface_edges(schema.id).map do |edge|
        interface_payload(edge)
      end
      payloads.sort_by { |payload| interface_sort_key(payload) }
    end

    def interface_payload(edge)
      payload = {
        "kind" => edge.kind,
        "target" => canonical_schema_id(edge.target),
        "items" => edge.items.sort_by(&:downcase),
      }
      payload["renames"] = sorted_renames(edge.renames) if edge.renames.any?
      payload
    end

    def sorted_renames(renames)
      renames.keys.sort.to_h { |name| [name, renames[name]] }
    end

    def interface_sort_key(payload)
      [payload["kind"], payload["target"].downcase,
       payload["items"].map(&:downcase)]
    end

    def canonical_schema_id(key)
      @schemas_by_key[key.downcase]&.id || key
    end

    def element_counts(schema)
      counts = @graph.schema_elements(schema.id)
        .group_by(&:kind).transform_values(&:length)
      counts.keys.sort.to_h { |kind| [kind, counts[kind]] }
    end

    def schema_payload(schema)
      {
        "kind" => "schema",
        "id" => schema.id,
        "source" => relative_source(schema),
        "counts" => element_counts(schema),
        "interfaces" => interface_payloads(schema),
        "dependency_closure" => dependency_closure_ids(schema),
        "dependents" => dependent_ids(schema),
      }
    end

    def dependency_closure_ids(schema)
      @graph.dependency_closure(schema.id)
        .map { |key| canonical_schema_id(key) }
        .sort_by(&:downcase)
    end

    def dependent_ids(schema)
      @graph.dependents_of(schema.id)
        .map { |key| canonical_schema_id(key) }
        .sort_by(&:downcase)
    end

    def shortest_path(from_id, to_id)
      target = to_id.downcase
      return [from_id] if from_id.downcase == target

      previous = { from_id.downcase => nil }
      queue = [from_id.downcase]
      found = nil
      until queue.empty?
        found = explore_neighbors(queue.shift, target, previous, queue)
        break if found
      end
      found ? reconstruct_path(found, previous) : nil
    end

    # Breadth-first expansion from one node; returns the target key when
    # reached, otherwise nil.
    def explore_neighbors(key, target, previous, queue)
      @graph.interface_targets(key).each do |neighbor|
        next if previous.key?(neighbor)

        previous[neighbor] = key
        return neighbor if neighbor == target

        queue << neighbor
      end
      nil
    end

    def reconstruct_path(key, previous)
      parent = previous[key]
      return [canonical_schema_id(key)] unless parent

      reconstruct_path(parent, previous) + [canonical_schema_id(key)]
    end

    def validate_pattern!(pattern)
      source = pattern.to_s
      raise UsageError, "search pattern must not be empty" if source.empty?

      source
    end

    def validate_search_kind!(kind)
      return if kind.nil?
      return if SEARCH_KINDS.include?(kind.to_s)

      raise UsageError,
            "unknown kind: #{kind} (expected: #{SEARCH_KINDS.join(', ')})"
    end

    def build_matcher(pattern, regex)
      return pattern.downcase unless regex == true

      Regexp.new(pattern, Regexp::IGNORECASE)
    rescue RegexpError => e
      raise UsageError, "invalid regular expression: #{e.message}"
    end

    def collect_matches(matcher, kind)
      matches = @declarations.values.flatten.filter_map do |declaration|
        candidate_match(declaration, matcher, kind)
      end
      matches.sort_by { |match| match_sort_key(match) }
    end

    def candidate_match(declaration, matcher, kind)
      return nil if kind && declaration.kind != kind
      return nil unless name_matches?(declaration.element.id, matcher)

      match_payload(declaration)
    end

    def name_matches?(name, matcher)
      return matcher.match?(name) if matcher.is_a?(Regexp)

      name.downcase.include?(matcher)
    end

    def match_sort_key(match)
      [match["schema"].downcase, match["element"].downcase, match["kind"]]
    end

    def element_match(declaration, kind)
      return nil if kind && declaration.kind != kind

      match_payload(declaration)
    end

    def match_payload(declaration)
      schema = declaration.schema
      element = declaration.element
      payload = match_fields(schema, element, declaration.kind)
      with_urn(payload, urn_for_entity(schema, element))
    end

    def match_fields(schema, element, kind)
      {
        "schema" => schema.id,
        "element" => element.id,
        "kind" => kind,
        "file" => relative_source(schema),
      }
    end

    def grouped_usages(records)
      records.group_by(&:schema)
        .sort_by { |schema_id, _| schema_id.downcase }
        .map do |schema_id, schema_records|
          schema_usage_group(schema_id, schema_records)
        end
    end

    def schema_usage_group(schema_id, records)
      schema = @schemas_by_key[schema_id.downcase]
      {
        "schema" => schema.id,
        "file" => relative_source(schema),
        "owners" => grouped_owners(records),
      }
    end

    def grouped_owners(records)
      groups = records.group_by { |usage| [usage.owner_kind, usage.owner] }
      groups.sort_by do |(kind, owner), _|
        [kind, owner.downcase]
      end.map do |(kind, owner), group|
        owner_payload(kind, owner, group)
      end
    end

    def owner_payload(kind, owner, records)
      {
        "owner" => owner,
        "owner_kind" => kind,
        "usages" => sorted_owner_usages(records),
      }
    end

    def sorted_owner_usages(records)
      records.map { |usage| usage_payload(usage) }
        .sort_by { |entry| [entry["kind"], entry["member"].to_s.downcase] }
    end

    def usage_payload(usage)
      payload = { "kind" => usage.kind }
      payload["member"] = usage.member if usage.member
      payload
    end

    def usage_records!(name)
      key = name.to_s.downcase
      declarations = @declarations[key]
      if declarations.nil? || declarations.empty?
        raise NotFoundError, "no declaration named #{name} in the corpus"
      end

      usage_index.records(key)
    end

    def usage_index
      @usage_index ||= UsageIndex.new(
        @schemas, @declarations, @renames_by_schema
      ).build
    end

    def urn_for_schema(schema)
      @urn&.for_schema(schema.id)
    end

    def urn_for_entity(schema, element)
      @urn&.for_entity("#{schema.id}.#{element.id}")
    end

    def with_urn(payload, urn)
      payload["urn"] = urn if @urn_base
      payload
    end

    def relative_source(schema)
      return nil unless schema.file

      Pathname.new(schema.file.to_s)
        .relative_path_from(Pathname.new(File.dirname(@manifest_file)))
        .to_s
    rescue ArgumentError
      schema.file.to_s
    end
  end
end
