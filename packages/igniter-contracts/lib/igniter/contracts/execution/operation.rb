# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      class Operation
        attr_reader :kind, :name, :attributes

        def initialize(kind:, name:, attributes: {})
          @kind = kind.to_sym
          @name = name.to_sym
          @attributes = attributes.transform_keys(&:to_sym).freeze
          freeze
        end

        def attribute(key)
          attributes.fetch(key.to_sym)
        end

        def attribute?(key)
          attributes.key?(key.to_sym)
        end

        def with_attributes(updated_attributes)
          self.class.new(kind: kind, name: name, attributes: updated_attributes)
        end

        def output?
          kind == :output
        end

        def source?
          kind == :input && attributes[:source] == true && attributes[:port_type].is_a?(Class) &&
            attributes[:port_type] < Igniter::Source
        end

        def binds_inputs?
          %i[compose compute finish].include?(kind) && attribute?(:inputs)
        end

        def input_bindings
          return unless binds_inputs?

          roots = attribute(:inputs)
          paths = attributes[:source_paths] || attributes[:projections]
          paths ? roots.merge(paths).freeze : roots
        end

        def to_h
          {
            kind: kind,
            name: name,
            attributes: StructuredDump.dump(attributes)
          }
        end
      end
    end
  end
end
