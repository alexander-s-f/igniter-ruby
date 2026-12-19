# frozen_string_literal: true

module Igniter
  # An effect owns the input record and the receipt contract, never an adapter.
  class Effect
    module CommandValue
      def effect = self.class.effect
      def inputs = to_h
      def describe = effect.describe
      def inspect = "#<command #{effect.name}>"
    end

    class << self
      private :new

      def purpose(text)
        definition.purpose(text)
      end

      def input(name, type)
        definition.field(name, type)
      end

      def output(name, type)
        raise Types::DefinitionError, "expected one :receipt output" unless name == :receipt && !@receipt_type

        valid = type.is_a?(Class) && (type < Record || type < Variant)
        raise Types::DefinitionError, "receipt must be a record or variant" unless valid

        @receipt_type = Types.validate!(type)
      end

      def receipt_type
        @receipt_type || raise(Types::DefinitionError, "missing :receipt output")
      end

      def command_type
        receipt_type
        definition.seal!
      end

      def build(**inputs) = command_type.build(**inputs)
      def build!(**inputs) = command_type.build!(**inputs)

      def describe
        catalog = Types::Catalog.new
        command = catalog.reference(command_type)
        shape = catalog.definitions.fetch(command)
        { effect: name, purpose: shape[:purpose], command: command, inputs: shape[:fields],
          outputs: { receipt: shape[:receipt] }.freeze, types: catalog.definitions.freeze }.freeze
      end

      private

      def definition
        @definition ||= begin
          raise Types::DefinitionError, "Command is reserved for the effect input" if const_defined?(:Command, false)

          owner = self
          type = Class.new(Record) do
            include CommandValue
            define_singleton_method(:effect) { owner }

            def self.shape(&reference)
              super.merge(effect: effect.name, receipt: reference.call(effect.receipt_type))
            end
            private_class_method :shape
          end
          const_set(:Command, type)
        end
      end
    end
  end
end
