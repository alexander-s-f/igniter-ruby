# frozen_string_literal: true

require_relative "types/admission"
require_relative "types/applied"
require_relative "types/map"
require_relative "types/catalog"

module Igniter
  # A restricted contract: one candidate in, one admitted value or violation out.
  # Graph execution, effects and profile registration are deliberately absent.
  class Type
    extend Types::Check

    class << self
      private :new, :allocate

      def inherited(child)
        super
        raise Types::DefinitionError, "declare a new business type instead of subclassing one" unless self == Type || superclass == Type

        child.instance_variable_set(:@rules, {})
      end

      def purpose(text)
        editable!
        @purpose = String.new(text).freeze
      end

      def seal!
        return self if @sealed
        raise Types::DefinitionError, "expected a concrete type" unless [Scalar, Collection, Dictionary, Record, Variant].include?(superclass)

        validate_definition!
        @rules.freeze
        @sealed = true
        self
      end

      def describe(&reference)
        seal!
        reference ||= Types::NAME
        details = shape(&reference)
        { name: name, kind: type_kind, purpose: @purpose, rules: @rules.keys.freeze }.merge(details).freeze
      end

      private

      def type_kind
        superclass.name.split("::").last.downcase.to_sym
      end

      def editable!
        raise Types::DefinitionError, "#{name} is sealed" if @sealed
      end

      def register_rule(key, predicate, dependencies)
        editable!
        raise Types::DefinitionError, "invalid rule name" unless key.is_a?(Symbol)
        raise Types::DefinitionError, "duplicate rule #{key}" if @rules.key?(key)

        @rules[key] = [predicate, dependencies].freeze
      end
    end
  end

  module Types
    # A refinement checks an admitted native value; it never converts it.
    module Refinement
      def base(type)
        editable!
        raise DefinitionError, "base already declared" if @base
        raise DefinitionError, "unsupported base for #{type_kind}" unless supported_base?(type)

        @base = type
      end

      def base_type
        seal!
        @base
      end

      def must(name, &predicate)
        params = predicate&.parameters
        unary = params&.size == 1 && %i[req opt].include?(params.first.first)
        symbol_proc = params == [[:req], [:rest]]
        raise DefinitionError, "a #{type_kind} rule takes one candidate" unless unary || symbol_proc

        register_rule(name, predicate, nil)
      end

      def admit(candidate, path)
        seal!
        value = Types.admit(@base, candidate, path)
        if value.is_a?(Violation)
          return value unless value.path == path

          return reject_at(path, value.code)
        end

        @rules.each do |key, (predicate, _)|
          return reject_at(path, :rule_failed, key) unless predicate.call(value)
        end
        value
      end

      private

      def validate_definition!
        raise DefinitionError, "missing #{type_kind} base" unless @base
      end

      def shape
        { base: yield(@base) }
      end
    end
  end

  class Scalar < Type
    extend Types::Refinement

    def self.supported_base?(type)
      Types::NATIVE.include?(type)
    end
    private_class_method :supported_base?
  end

  class Collection < Type
    extend Types::Refinement

    def self.supported_base?(type)
      type.is_a?(Types::Applied) && %i[List NonEmptyList].include?(type.kind)
    end
    private_class_method :supported_base?
  end

  class Dictionary < Type
    extend Types::Refinement

    def self.supported_base?(type)
      type.is_a?(Types::MapType)
    end
    private_class_method :supported_base?
  end
end

require_relative "types/record"
require_relative "types/variant"
