# frozen_string_literal: true

require "expressir"
require "expressir/changes"

module Suma
  # S11 native EXPRESS schema diff: computes an
  # +Expressir::Changes::SchemaChange+ directly from two parsed schema
  # models, with no eengine binary. Mappings are out of native scope
  # (empty mapping lists); eengine remains the engine for those.
  #
  # Every modified schema-level declaration produces one ItemChange whose
  # +description+ array lists deterministic per-delta lines in
  # eengine-compatible style; added and removed declarations produce
  # addition/deletion ItemChanges.
  class NativeSchemaDiffer
    DECLARATION_TYPES = [
      [Expressir::Model::Declarations::Entity, "ENTITY"],
      [Expressir::Model::Declarations::Type, "TYPE"],
      [Expressir::Model::Declarations::Function, "FUNCTION"],
      [Expressir::Model::Declarations::Procedure, "PROCEDURE"],
      [Expressir::Model::Declarations::Rule, "RULE"],
      [Expressir::Model::Declarations::Constant, "CONSTANT"],
      [Expressir::Model::Declarations::SubtypeConstraint,
       "SUBTYPE_CONSTRAINT"],
    ].map(&:freeze).freeze

    attr_reader :trial_schema, :reference_schema, :schema_name

    # @param trial_model [Expressir::Model::ExpFile,
    #   Expressir::Model::Declarations::Schema] parsed trial schema
    # @param reference_model [Expressir::Model::ExpFile,
    #   Expressir::Model::Declarations::Schema] parsed reference schema
    # @param schema_name [String, nil] name recorded on the SchemaChange
    def initialize(trial_model, reference_model, schema_name: nil)
      @trial_schema = extract_schema(trial_model)
      @reference_schema = extract_schema(reference_model)
      @schema_name = schema_name || @trial_schema.id
    end

    # @return [Hash] +{additions:, modifications:, deletions:}+ ItemChange
    #   arrays (memoized)
    def changes
      @changes ||= build_changes
    end

    # @return [Boolean] whether any declaration differs
    def changed?
      changes.values.any? { |items| !items.empty? }
    end

    # Build or update a SchemaChange for +version+.
    #
    # @param version [String, Integer]
    # @param existing_change_schema [Expressir::Changes::SchemaChange, nil]
    # @return [Expressir::Changes::SchemaChange]
    def diff(version:, existing_change_schema: nil)
      schema_change = existing_change_schema ||
        Expressir::Changes::SchemaChange.new(schema: @schema_name)
      schema_change.add_or_update_version(
        version, nil,
        additions: changes[:additions],
        modifications: changes[:modifications],
        deletions: changes[:deletions]
      )
      schema_change
    end

    private

    def extract_schema(model)
      return model if model.is_a?(Expressir::Model::Declarations::Schema)

      schema = Array(model.schemas).first
      raise ArgumentError, "model declares no schema" unless schema

      schema
    end

    def build_changes
      trial = declarations(@trial_schema)
      reference = declarations(@reference_schema)
      {
        additions: addition_changes(trial, reference),
        modifications: modification_changes(trial, reference),
        deletions: deletion_changes(trial, reference),
      }
    end

    def declarations(schema)
      Array(schema.children).each_with_object({}) do |child, map|
        label = declaration_type(child)
        next unless label

        map[[label, normalize(child.id)]] = child
      end
    end

    def declaration_type(declaration)
      entry = DECLARATION_TYPES.find do |klass, _label|
        declaration.is_a?(klass)
      end
      entry&.last
    end

    def addition_changes(trial, reference)
      sorted_keys(trial.keys - reference.keys).map do |key|
        label = key.first
        declaration = trial.fetch(key)
        item_change(label, declaration.id,
                    [addition_description(label, declaration)])
      end
    end

    def deletion_changes(trial, reference)
      sorted_keys(reference.keys - trial.keys).map do |key|
        label = key.first
        declaration = reference.fetch(key)
        item_change(label, declaration.id,
                    ["#{label} #{declaration.id} removed"])
      end
    end

    def modification_changes(trial, reference)
      sorted_keys(trial.keys & reference.keys).filter_map do |key|
        item_for_modification(key, reference.fetch(key), trial.fetch(key))
      end
    end

    def sorted_keys(keys)
      keys.sort_by { |label, name| [label, name] }
    end

    def item_for_modification(key, old_declaration, new_declaration)
      label = key.first
      descriptions = modification_descriptions(label, old_declaration,
                                               new_declaration)
      return nil if descriptions.empty?

      item_change(label, new_declaration.id, descriptions)
    end

    def item_change(type, name, descriptions)
      Expressir::Changes::ItemChange.new(
        type: type, name: name, description: descriptions,
      )
    end

    def addition_description(label, declaration)
      if label == "TYPE"
        source = source_text(declaration.underlying_type)
        "#{label} #{declaration.id}: #{source} added"
      else
        "#{label} #{declaration.id} added"
      end
    end

    def modification_descriptions(label, old_declaration, new_declaration)
      if %w[ENTITY TYPE].include?(label)
        structural_descriptions(label, old_declaration, new_declaration)
      else
        member_descriptions(label, old_declaration, new_declaration)
      end
    end

    def structural_descriptions(label, old_decl, new_decl)
      if label == "ENTITY"
        entity_descriptions(old_decl, new_decl)
      else
        type_descriptions(old_decl, new_decl)
      end
    end

    def member_descriptions(label, old_decl, new_decl)
      case label
      when "FUNCTION" then function_descriptions(old_decl, new_decl)
      when "PROCEDURE" then procedure_descriptions(old_decl, new_decl)
      when "RULE" then rule_descriptions(old_decl, new_decl)
      when "CONSTANT" then constant_descriptions(old_decl, new_decl)
      when "SUBTYPE_CONSTRAINT"
        constraint_descriptions(old_decl, new_decl)
      else []
      end
    end

    def prefixed(label, name, deltas)
      deltas.map { |delta| "#{label} #{name}: #{delta}" }
    end

    # --- ENTITY -------------------------------------------------------

    def entity_descriptions(old_entity, new_entity)
      deltas = entity_flag_deltas(old_entity, new_entity)
      deltas.concat(entity_supertype_deltas(old_entity, new_entity))
      deltas.concat(attribute_deltas(old_entity, new_entity))
      deltas.concat(where_rule_deltas(old_entity, new_entity))
      prefixed("ENTITY", new_entity.id, deltas)
    end

    def entity_flag_deltas(old_entity, new_entity)
      old_flag = old_entity.abstract == true
      new_flag = new_entity.abstract == true
      return [] if old_flag == new_flag

      ["ABSTRACT changed from #{old_flag} to #{new_flag}"]
    end

    def entity_supertype_deltas(old_entity, new_entity)
      old_supers = reference_ids(old_entity.subtype_of).sort
      new_supers = reference_ids(new_entity.subtype_of).sort
      deltas = supertype_list_delta(old_supers, new_supers)
      deltas.concat(supertype_expression_delta(old_entity, new_entity))
      deltas
    end

    def supertype_list_delta(old_supers, new_supers)
      return [] if old_supers == new_supers

      ["Supertypes changed from #{list_text(old_supers)} " \
       "to #{list_text(new_supers)}"]
    end

    def supertype_expression_delta(old_entity, new_entity)
      old_expr = source_text(old_entity.supertype_expression)
      new_expr = source_text(new_entity.supertype_expression)
      return [] if old_expr == new_expr

      ["Supertype expression changed from #{text_or_none(old_expr)} " \
       "to #{text_or_none(new_expr)}"]
    end

    def attribute_deltas(old_entity, new_entity)
      old_attrs = attributes_by_name(old_entity)
      new_attrs = attributes_by_name(new_entity)
      deltas = Array(new_entity.attributes).flat_map do |attribute|
        attribute_change_deltas(old_attrs[normalize(attribute.id)], attribute)
      end
      deltas.concat(removed_attribute_deltas(old_entity, new_attrs))
    end

    def removed_attribute_deltas(old_entity, new_attrs)
      Array(old_entity.attributes).filter_map do |attribute|
        next if new_attrs.key?(normalize(attribute.id))

        "#{attribute_label(attribute)} removed"
      end
    end

    def attribute_change_deltas(old_attr, new_attr)
      return ["#{attribute_label(new_attr)} added"] if old_attr.nil?

      deltas = attribute_kind_delta(old_attr, new_attr)
      deltas.concat(attribute_type_delta(old_attr, new_attr))
      deltas.concat(attribute_optionality_delta(old_attr, new_attr))
      deltas.concat(attribute_expression_delta(old_attr, new_attr))
    end

    def attribute_kind_delta(old_attr, new_attr)
      old_kind = attribute_kind(old_attr)
      new_kind = attribute_kind(new_attr)
      return [] if old_kind == new_kind

      ["#{attribute_label(new_attr)} changed from #{old_kind} " \
       "to #{new_kind}"]
    end

    def attribute_type_delta(old_attr, new_attr)
      old_type = source_text(old_attr.type)
      new_type = source_text(new_attr.type)
      return [] if old_type == new_type

      ["#{attribute_label(new_attr)} type changed from #{old_type} " \
       "to #{new_type}"]
    end

    def attribute_optionality_delta(old_attr, new_attr)
      old_opt = old_attr.optional == true
      new_opt = new_attr.optional == true
      return [] if old_opt == new_opt

      change = if new_opt
                 "mandatory changed to OPTIONAL"
               else
                 "OPTIONAL changed to mandatory"
               end
      ["#{attribute_label(new_attr)} #{change}"]
    end

    def attribute_expression_delta(old_attr, new_attr)
      old_expr = source_text(old_attr.expression)
      new_expr = source_text(new_attr.expression)
      return [] if old_expr == new_expr

      ["#{attribute_label(new_attr)} expression changed from " \
       "#{text_or_none(old_expr)} to #{text_or_none(new_expr)}"]
    end

    def attributes_by_name(entity)
      Array(entity.attributes).to_h do |attribute|
        [normalize(attribute.id), attribute]
      end
    end

    def attribute_kind(attribute)
      attribute.kind.to_s.upcase
    end

    def attribute_label(attribute)
      name = attribute.id
      case attribute_kind(attribute)
      when "DERIVED" then "Derived Attribute #{name}"
      when "INVERSE" then "Inverse Attribute #{name}"
      else "Attribute #{name}"
      end
    end

    # --- TYPE ---------------------------------------------------------

    def type_descriptions(old_type, new_type)
      deltas = type_underlying_deltas(old_type, new_type)
      deltas.concat(where_rule_deltas(old_type, new_type))
      prefixed("TYPE", new_type.id, deltas)
    end

    def type_underlying_deltas(old_type, new_type)
      old_source = source_text(old_type.underlying_type)
      new_source = source_text(new_type.underlying_type)
      return [] if old_source == new_source

      ["Underlying Type changed from #{old_source} to #{new_source}"]
    end

    # --- WHERE RULES --------------------------------------------------

    def where_rule_deltas(old_element, new_element)
      old_rules = where_rules_by_name(old_element)
      new_rules = where_rules_by_name(new_element)
      changed_where_rule_deltas(new_element, old_rules) +
        removed_where_rule_deltas(old_element, new_rules)
    end

    def where_rules_by_name(element)
      Array(element.where_rules).to_h do |rule|
        [normalize(rule.id), rule]
      end
    end

    def changed_where_rule_deltas(new_element, old_rules)
      Array(new_element.where_rules).filter_map do |rule|
        where_rule_delta(old_rules[normalize(rule.id)], rule)
      end
    end

    def where_rule_delta(old_rule, new_rule)
      return "WHERE rule #{new_rule.id} added" if old_rule.nil?

      old_expr = source_text(old_rule.expression)
      new_expr = source_text(new_rule.expression)
      return nil if old_expr == new_expr

      "WHERE rule #{new_rule.id} changed from #{old_expr} to #{new_expr}"
    end

    def removed_where_rule_deltas(old_element, new_rules)
      Array(old_element.where_rules).filter_map do |rule|
        next if new_rules.key?(normalize(rule.id))

        "WHERE rule #{rule.id} removed"
      end
    end

    # --- FUNCTION / PROCEDURE ----------------------------------------

    def function_descriptions(old_function, new_function)
      deltas = parameter_deltas(old_function, new_function)
      old_return = source_text(old_function.return_type)
      new_return = source_text(new_function.return_type)
      if old_return != new_return
        deltas << "Return type changed from #{old_return} to #{new_return}"
      end
      prefixed("FUNCTION", new_function.id, deltas)
    end

    def procedure_descriptions(old_procedure, new_procedure)
      prefixed("PROCEDURE", new_procedure.id,
               parameter_deltas(old_procedure, new_procedure))
    end

    def parameter_deltas(old_decl, new_decl)
      old_params = parameters_by_name(old_decl)
      new_params = parameters_by_name(new_decl)
      deltas = Array(new_decl.parameters).flat_map do |parameter|
        parameter_change_deltas(old_params[normalize(parameter.id)], parameter)
      end
      deltas.concat(removed_parameter_deltas(old_decl, new_params))
    end

    def parameters_by_name(declaration)
      Array(declaration.parameters).to_h do |parameter|
        [normalize(parameter.id), parameter]
      end
    end

    def parameter_change_deltas(old_param, new_param)
      return ["Parameter #{new_param.id} added"] if old_param.nil?

      deltas = parameter_type_deltas(old_param, new_param)
      deltas.concat(parameter_optionality_deltas(old_param, new_param))
      deltas.concat(parameter_var_deltas(old_param, new_param))
      deltas
    end

    def parameter_type_deltas(old_param, new_param)
      old_type = source_text(old_param.type)
      new_type = source_text(new_param.type)
      return [] if old_type == new_type

      ["Parameter #{new_param.id} type changed from #{old_type} " \
       "to #{new_type}"]
    end

    def parameter_optionality_deltas(old_param, new_param)
      old_opt = parameter_optional?(old_param)
      new_opt = parameter_optional?(new_param)
      return [] if old_opt == new_opt

      change = if new_opt
                 "mandatory changed to OPTIONAL"
               else
                 "OPTIONAL changed to mandatory"
               end
      ["Parameter #{new_param.id} #{change}"]
    end

    def parameter_optional?(parameter)
      return false unless parameter.class.attributes.key?(:optional)

      parameter.optional == true
    end

    def parameter_var_deltas(old_param, new_param)
      old_var = old_param.var == true
      new_var = new_param.var == true
      return [] if old_var == new_var

      change = new_var ? "changed to a VAR parameter" : "VAR changed to non-VAR"
      ["Parameter #{new_param.id} #{change}"]
    end

    def removed_parameter_deltas(old_decl, new_params)
      Array(old_decl.parameters).filter_map do |parameter|
        next if new_params.key?(normalize(parameter.id))

        "Parameter #{parameter.id} removed"
      end
    end

    # --- RULE ---------------------------------------------------------

    def rule_descriptions(old_rule, new_rule)
      deltas = rule_applies_to_deltas(old_rule, new_rule)
      deltas.concat(where_rule_deltas(old_rule, new_rule))
      prefixed("RULE", new_rule.id, deltas)
    end

    def rule_applies_to_deltas(old_rule, new_rule)
      old_targets = reference_ids(old_rule.applies_to).sort
      new_targets = reference_ids(new_rule.applies_to).sort
      return [] if old_targets == new_targets

      ["Applies to changed from #{list_text(old_targets)} " \
       "to #{list_text(new_targets)}"]
    end

    # --- CONSTANT -----------------------------------------------------

    def constant_descriptions(old_constant, new_constant)
      deltas = constant_type_delta(old_constant, new_constant)
      deltas.concat(constant_value_delta(old_constant, new_constant))
      prefixed("CONSTANT", new_constant.id, deltas)
    end

    def constant_type_delta(old_constant, new_constant)
      old_type = source_text(old_constant.type)
      new_type = source_text(new_constant.type)
      return [] if old_type == new_type

      ["Constant type changed from #{old_type} to #{new_type}"]
    end

    def constant_value_delta(old_constant, new_constant)
      old_value = source_text(old_constant.expression)
      new_value = source_text(new_constant.expression)
      return [] if old_value == new_value

      ["Constant value changed from #{old_value} to #{new_value}"]
    end

    # --- SUBTYPE_CONSTRAINT -------------------------------------------

    def constraint_descriptions(old_constraint, new_constraint)
      deltas = constraint_flag_deltas(old_constraint, new_constraint)
      deltas.concat(constraint_applies_delta(old_constraint, new_constraint))
      deltas.concat(constraint_total_over_delta(old_constraint, new_constraint))
      deltas.concat(constraint_supertype_delta(old_constraint, new_constraint))
      prefixed("SUBTYPE_CONSTRAINT", new_constraint.id, deltas)
    end

    def constraint_flag_deltas(old_constraint, new_constraint)
      old_flag = old_constraint.abstract == true
      new_flag = new_constraint.abstract == true
      return [] if old_flag == new_flag

      ["ABSTRACT changed from #{old_flag} to #{new_flag}"]
    end

    def constraint_applies_delta(old_constraint, new_constraint)
      old_ref = reference_id(old_constraint.applies_to)
      new_ref = reference_id(new_constraint.applies_to)
      return [] if old_ref == new_ref

      ["Applies to changed from #{text_or_none(old_ref)} " \
       "to #{text_or_none(new_ref)}"]
    end

    def constraint_total_over_delta(old_constraint, new_constraint)
      old_ids = reference_ids(old_constraint.total_over).sort
      new_ids = reference_ids(new_constraint.total_over).sort
      return [] if old_ids == new_ids

      ["TOTAL_OVER changed from #{list_text(old_ids)} " \
       "to #{list_text(new_ids)}"]
    end

    def constraint_supertype_delta(old_constraint, new_constraint)
      old_expr = source_text(old_constraint.supertype_expression)
      new_expr = source_text(new_constraint.supertype_expression)
      return [] if old_expr == new_expr

      ["Supertype expression changed from #{text_or_none(old_expr)} " \
       "to #{text_or_none(new_expr)}"]
    end

    # --- shared helpers -----------------------------------------------

    def reference_ids(references)
      Array(references).filter_map { |ref| reference_id(ref) }
    end

    def reference_id(reference)
      return nil unless reference.is_a?(Expressir::Model::References::SimpleReference)

      reference.id
    end

    def source_text(element)
      return "" if element.nil?

      element.source.to_s.gsub(/\s+/, " ").strip
    end

    def text_or_none(value)
      value.to_s.empty? ? "(none)" : value.to_s
    end

    def list_text(values)
      values.empty? ? "(none)" : values.join(", ")
    end

    def normalize(name)
      name&.to_s&.downcase
    end
  end
end
