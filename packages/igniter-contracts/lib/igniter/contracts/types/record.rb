# frozen_string_literal: true

module Igniter
  module Types
    module Value
      def self.included(type)
        type.extend(Construction)
      end

      module Construction
        def build(**fields)
          check(fields)
        end

        def build!(**fields)
          build(**fields).value!
        end

        def admit(candidate, path)
          seal!
          return candidate if candidate.instance_of?(self) && candidate.frozen? && candidate.instance_variable_get(:@admitted_as).equal?(self)
          return reject_at(path, :wrong_type) unless candidate.instance_of?(Hash)

          construct(candidate, path)
        end

        private

        def validate_field!(key, type)
          reserved = !key.is_a?(Symbol) || key == :tag || method_defined?(key) || private_method_defined?(key)
          raise DefinitionError, "invalid or reserved field #{key}" if reserved
          raise DefinitionError, "recursive field #{key}" if type.equal?(self)

          Types.validate!(type)
        end

        def admit_fields(fields, candidate, path)
          missing = fields.keys.find { |key| !candidate.key?(key) }
          return reject_at(path + [missing], :missing_field) if missing
          return reject_at(path, :unexpected_field) unless fields.size == candidate.size

          fields.to_h do |key, type|
            value = Types.admit(type, candidate.fetch(key), path + [key])
            return value if value.is_a?(Violation)

            [key, value]
          end
        end
      end

      def initialize(attributes)
        @admitted_as = self.class
        @attributes = attributes.freeze
        freeze
      end

      def to_h
        @attributes
      end

      # Traverse the admitted snapshot, never a user-defined reader or to_h override.
      ATTRIBUTES = instance_method(:to_h)
      private_constant :ATTRIBUTES

      def self.field(value, key)
        ATTRIBUTES.bind_call(value).fetch(key)
      end

      def self.project(value, path)
        path.drop(1).reduce(value) { |record, key| field(record, key) }
      end

      def deconstruct_keys(_keys)
        @attributes
      end

      def ==(other)
        other.instance_of?(self.class) && @attributes == other.to_h
      end

      private

      def initialize_copy(_source)
        raise TypeError, "admitted values cannot be copied"
      end

      def method_missing(key, *args, &block)
        return @attributes.fetch(key) if args.empty? && !block && @attributes.key?(key)

        super
      end

      def respond_to_missing?(key, include_private = false)
        @attributes.key?(key) || super
      end
    end
  end

  class Record < Type
    include Types::Value

    class << self
      def field(key, type)
        editable!
        @fields ||= {}
        raise Types::DefinitionError, "duplicate field #{key}" if @fields.key?(key)

        @fields[key] = validate_field!(key, type)
      end

      def fields
        seal!
        @fields
      end

      def must(name, &predicate)
        params = predicate&.parameters || []
        valid = params.any? && params.all? { |kind, key| kind == :keyreq && @fields&.key?(key) }
        raise Types::DefinitionError, "rule #{name} requires declared field keywords" unless valid

        register_rule(name, predicate, params.map(&:last).freeze)
      end

      private

      def validate_definition!
        raise Types::DefinitionError, "record needs fields" unless @fields&.any?

        @fields.freeze
      end

      def construct(candidate, path)
        values = admit_fields(@fields, candidate, path)
        return values if values.is_a?(Types::Violation)

        @rules.each do |key, (predicate, dependencies)|
          return reject_at(path, :rule_failed, key) unless predicate.call(**values.slice(*dependencies))
        end
        new(values)
      end

      def shape(&reference)
        { fields: @fields.transform_values(&reference).freeze,
          rule_inputs: @rules.transform_values(&:last).freeze }
      end
    end
  end
end
