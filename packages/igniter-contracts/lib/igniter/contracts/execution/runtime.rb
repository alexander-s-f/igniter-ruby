# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      class Runtime
        class << self
          def execute(compiled_graph, inputs:, profile:)
            validate_profile!(compiled_graph, profile: profile)

            ports = PortAdmission.new(compiled_graph, inputs) if compiled_graph.typed?
            normalized_inputs = NamedValues.new(inputs) unless ports
            state = MutableNamedValues.new
            outputs = MutableNamedValues.new
            finished_by = nil
            trace = Explanation.new(compiled_graph)

            compiled_graph.operations.each do |operation|
              handler = profile.runtime_handler(operation.kind)
              arguments = ports ? ports.inputs_for(operation, state) : normalized_inputs
              value = handler.call(operation: operation, state: state, outputs: outputs, inputs: arguments,
                                   profile: profile, &trace.receiver(operation))
              value = ports.accept(operation, value) if ports
              trace.record(operation, value)
              if operation.kind == :finish
                next if value.nil?

                FlowControl.complete(compiled_graph, operation, value, outputs, ports: ports, state: state)
                finished_by = operation.name
                break
              end

              state.write(operation.name, value) unless operation.output?
              outputs.write(operation.name, value) if operation.output?
            end

            ExecutionResult.new(
              state: state.snapshot(typed: compiled_graph.typed?),
              outputs: outputs.snapshot(typed: compiled_graph.typed?),
              finished_by: finished_by,
              explanation: trace.finish(outputs, finished_by, ports: ports&.snapshot),
              profile_fingerprint: profile.fingerprint,
              compiled_graph: compiled_graph
            )
          end

          private

          def validate_profile!(compiled_graph, profile:)
            return if compiled_graph.profile_fingerprint == profile.fingerprint

            raise ProfileMismatchError,
                  "compiled graph fingerprint #{compiled_graph.profile_fingerprint} does not match profile #{profile.fingerprint}"
          end
        end
      end
    end
  end
end
