# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # One per inline run. Only direct bindings from the current, checked
      # state may skip admission at the exact child graph they were built for.
      class PortAdmission
        class BoundInputs < PortValues
          attr_reader :graph, :path

          def initialize(node, state, path)
            @graph = node.attribute(:compiled_graph)
            @path = path.freeze
            super(PortAdmission.arguments(node, state))
          end
        end
        private_constant :BoundInputs

        def self.arguments(node, state)
          node.attribute(:inputs).each_key.to_h { |key| [key, read(node, key, state)] }
        end

        def self.read(node, key, state)
          source = node.attribute(:inputs).fetch(key)
          projection = node.attributes.dig(:projections, key)
          return state.fetch(source) unless projection

          value = case state
                  when SourceReads then state.projection_root(source)
                  else state.fetch(source)
                  end
          # Match on the framework class, never on a product record's is_a?.
          case value
          when Igniter::Source::Binding
            Types::Value.project(value.field(projection[1]), projection.drop(1))
          else
            Types::Value.project(value, projection)
          end
        end

        attr_reader :inputs

        def initialize(graph, inputs)
          child = inputs.instance_of?(BoundInputs) && inputs.graph.equal?(graph)
          prepared = inputs.instance_of?(Contract::Request) && inputs.graph.equal?(graph)
          @path = child ? inputs.path : []
          @receipts = { inputs: {}, nodes: {}, outputs: {} }
          @inputs = prepare_inputs(graph, inputs, child || prepared)
        end

        def inputs_for(node, state)
          return @inputs unless node.kind == :compose

          BoundInputs.new(node, state, @path + [node.name])
        end

        def accept(node, candidate)
          case node.kind
          when :fact
            origin, value = candidate
            @receipts[:nodes][node.name] = origin
            return value
          when :compute then return admit!(node, candidate, :nodes)
          when :compose then @receipts[:nodes][node.name] = :reused
          when :output then @receipts[:outputs][node.name] = :reused
          end
          candidate
        end

        def early_output(port, candidate, exit_name)
          admit!(port, candidate, :outputs, @path + [exit_name, port.name])
        end

        def outcome(port, exit_node, tag, state)
          type = port.attribute(:port_type)
          descriptor = type.variants.fetch(tag)
          attributes = { tag: tag }
          descriptor.fields.each do |key, field_type|
            value = PortAdmission.read(exit_node, key, state)
            if field_type.is_a?(Types::Applied) && field_type.kind == :NonEmptyList && value.empty?
              path = @path + [exit_node.name, port.name, tag, key]
              violation = Types::Violation.new(type: field_type.name, path: path.freeze, code: :empty_list)
              raise Types::AdmissionError, violation.freeze
            end
            attributes[key] = value
          end

          # Every field is a compiler-checked edge from admitted state, not a
          # Ruby return. Only the list refinement above can still fail.
          result = type.__send__(:new, attributes)
          @receipts[:outputs][port.name] = :admitted
          result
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

            if bound && !port.source?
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
          PortValues.new(admitted)
        end

        def admit!(port, candidate, group, path = @path + [port.name])
          if port.source?
            unless candidate.instance_of?(Igniter::Source::Binding) &&
                   candidate.schema.equal?(port.attribute(:port_type)) && !candidate.closed?
              violation = Types::Violation.new(type: port.attribute(:port_type).name, path: path.freeze, code: :invalid_source)
              raise Types::AdmissionError, violation.freeze
            end
            candidate.validate!(path)
            @receipts[group][port.name] = :bound
            return candidate
          end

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
