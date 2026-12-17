# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # One per inline run. Only direct bindings from the current, checked
      # state may skip admission at the exact child graph they were built for.
      class PortAdmission
        class BoundInputs < NamedValues
          attr_reader :graph, :path

          def initialize(node, state, path)
            @graph = node.attribute(:compiled_graph)
            @path = path.freeze
            values = node.attribute(:inputs).to_h do |target, source|
              value = state.fetch(source)
              projection = node.attributes.dig(:projections, target)
              value = Types::Value.project(value, projection) if projection
              [target, value]
            end
            super(values)
          end
        end
        private_constant :BoundInputs

        def initialize(graph, inputs)
          bound = inputs.is_a?(BoundInputs) && inputs.graph.equal?(graph)
          @path = bound ? inputs.path : []
          @receipts = { inputs: {}, nodes: {}, outputs: {} }
          @inputs = prepare_inputs(graph, inputs, bound)
        end

        def inputs_for(node, state)
          return @inputs unless node.kind == :compose

          BoundInputs.new(node, state, @path + [node.name])
        end

        def accept(node, candidate)
          case node.kind
          when :compute then return admit!(node, candidate, :nodes)
          when :compose then @receipts[:nodes][node.name] = :reused
          when :output then @receipts[:outputs][node.name] = :reused
          end
          candidate
        end

        def early_output(port, candidate, exit_name)
          admit!(port, candidate, :outputs, @path + [exit_name, port.name])
        end

        def snapshot
          @receipts.each_value(&:freeze).freeze
        end

        private

        def prepare_inputs(graph, inputs, bound)
          raw = inputs.is_a?(NamedValues) ? inputs : NamedValues.new(inputs)
          admitted = {}
          graph.operations.each do |port|
            next unless port.kind == :input

            if bound
              @receipts[:inputs][port.name] = :reused
              next
            end

            unless raw.key?(port.name)
              violation = Types::Violation.new(type: port.attribute(:port_type).name, path: [port.name].freeze, code: :missing_input)
              raise Types::AdmissionError, violation.freeze
            end
            admitted[port.name] = admit!(port, raw.fetch(port.name), :inputs)
          end
          return raw if bound

          if raw.length != admitted.length
            violation = Types::Violation.new(type: "inputs", path: [].freeze, code: :unexpected_input)
            raise Types::AdmissionError, violation.freeze
          end
          NamedValues.new(admitted)
        end

        def admit!(port, candidate, group, path = @path + [port.name])
          value = Types.admit(port.attribute(:port_type), candidate, path)
          raise Types::AdmissionError, value if value.is_a?(Types::Violation)

          reused = value.is_a?(Types::Value) && value.equal?(candidate)
          @receipts[group][port.name] = reused ? :reused : :admitted
          value
        end
      end
    end
  end
end
