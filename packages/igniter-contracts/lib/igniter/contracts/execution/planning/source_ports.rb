# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Lower a qualified fact to an ordinary planned producer. Only its first
      # reference declares it; the execution segments decide whether to read it.
      class SourcePorts
        # The normalizer hook requires profile:, but source paths are profile-independent.
        def self.normalize(operations:, profile:) # rubocop:disable Lint/UnusedMethodArgument
          new.normalize(operations)
        end

        # A callable depends on the source port. Which facts it reads is
        # decided by Ruby, not by the compiler. Payload edges stay static.
        def self.readers(operations)
          ports = operations.filter_map { |op| op.name if op.source? && op.attributes[:reader] }
          return {}.freeze if ports.empty?

          operations.each_with_object({}) do |op, readers|
            keys = case op.kind
                   when :compute then direct_dependencies(op)
                   when :finish then op.attributes.dig(:route, :guard)
                   end
            next unless keys

            names = keys & ports
            readers[op.name] = names.freeze unless names.empty?
          end.freeze
        end

        # A projected field is data, not a request for the whole source.
        # Keep explicit aliases distinct even when they share the same root.
        def self.direct_dependencies(node)
          return node.attributes.fetch(:depends_on, []) unless node.binds_inputs?

          paths = node.attributes.fetch(:projections, {})
          node.attribute(:inputs).except(*paths.keys).values
        end

        def initialize
          @schemas = {}
          @facts = {}
          @operations = []
        end

        def normalize(operations)
          operations.each do |node|
            type = node.attributes[:port_type]
            if node.kind == :input && !node.source? && type.is_a?(Class) && type < Igniter::Source
              @schemas[node.name] = type.facts
              node = node.with_attributes(node.attributes.merge(source: true, reader: true))
            elsif !@schemas.empty? && node.attribute?(:projections) && node.binds_inputs?
              node = bind(node)
            end
            @operations << node
          end
          @operations
        end

        private

        def bind(node)
          paths = node.attribute(:projections)
          qualified = paths.select { |_, (root, key)| @schemas[root]&.key?(key) }
          return node if qualified.empty?

          inputs = node.attribute(:inputs).dup
          projections = paths.except(*qualified.keys)
          qualified.each do |target, (root, key, *fields)|
            name = @facts[[root, key]] ||= declare_fact(root, key)
            inputs[target] = name
            projections[target] = [name, *fields].freeze unless fields.empty?
          end

          # Preserve author-facing paths independently of the runtime's roots.
          attributes = node.attributes.merge(inputs: inputs.freeze, projections: projections.freeze,
                                             source_paths: paths)
          # OutcomePlan separates a finish's guard from its payload afterwards.
          attributes[:depends_on] = inputs.values.grep(Symbol).uniq.freeze unless node.kind == :finish
          node.with_attributes(attributes)
        end

        def declare_fact(root, key)
          name = :"#{root}.#{key}"
          @operations << Operation.new(kind: :fact, name: name,
                                       attributes: { depends_on: [root].freeze, fact_name: key,
                                                     port_type: @schemas.fetch(root).fetch(key) })
          name
        end
      end
    end
  end
end
