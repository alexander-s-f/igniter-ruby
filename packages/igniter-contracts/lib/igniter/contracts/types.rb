# frozen_string_literal: true

require_relative "types/admission"
require_relative "types/applied"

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
        raise Types::DefinitionError, "expected a concrete type" unless [Scalar, Record, Variant].include?(superclass)

        validate_definition!
        @rules.freeze
        @sealed = true
        self
      end

      def describe
        seal!
        { name: name, kind: superclass.name.split("::").last.downcase.to_sym,
          purpose: @purpose, rules: @rules.keys }.merge(shape)
      end

      private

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

  class Scalar < Type
    class << self
      def base(type)
        editable!
        raise Types::DefinitionError, "base already declared" if @base
        raise Types::DefinitionError, "unsupported base" unless Types::NATIVE.include?(type)

        @base = type
      end

      def must(name, &predicate)
        params = predicate&.parameters
        unary = params&.size == 1 && %i[req opt].include?(params.first.first)
        symbol_proc = params == [[:req], [:rest]]
        raise Types::DefinitionError, "a scalar rule takes one candidate" unless unary || symbol_proc

        register_rule(name, predicate, nil)
      end

      def admit(candidate, path)
        seal!
        return reject_at(path, :wrong_type) unless candidate.instance_of?(@base)

        value = Types.admit(@base, candidate, path)
        @rules.each do |key, (predicate, _)|
          return reject_at(path, :rule_failed, key) unless predicate.call(value)
        end
        value
      end

      private

      def validate_definition!
        raise Types::DefinitionError, "missing scalar base" unless @base
      end

      def shape
        { base: @base.name }
      end
    end
  end
end

require_relative "types/record"
require_relative "types/variant"
