# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      module FlowControl
        module_function

        def validate(operations:, **)
          exits = operations.select { |op| op.kind == :finish }.map(&:name)
          return [] if exits.empty?

          findings = []
          available = []
          first_output = operations.index(&:output?) || operations.length
          last_input = operations.rindex { |op| op.kind == :input } || -1
          operations.each_with_index do |op, index|
            dependencies = op.output? ? [op.name] : Array(op.attributes[:depends_on])
            if op.kind == :finish
              missing = dependencies - available
              findings << issue(op, "unavailable dependencies: #{missing.join(", ")}") unless missing.empty?
              findings << issue(op, "requires a callable") unless op.attribute?(:route) || op.attributes[:callable].respond_to?(:call)
              findings << issue(op, "must appear before outputs") if index > first_output
              findings << issue(op, "must appear after inputs") if index < last_input
            else
              used = dependencies & exits
              findings << issue(op, "finish is not data: #{used.join(", ")}") unless used.empty?
              available << op.name unless op.output?
            end
          end
          findings
        end

        def issue(operation, message)
          ValidationFinding.new(code: :invalid_flow, subjects: [operation.name],
                                message: "#{operation.kind} :#{operation.name} #{message}")
        end

        def handle_finish(operation:, state:, **)
          route = operation.attributes[:route]
          return BaselineRuntime.handle_compute(operation: operation, state: state) unless route

          if route.key?(:from)
            tag = Types::Value.field(state.fetch(route[:from]), :tag)
            return tag if route.fetch(:cases).include?(tag)

            return nil
          end
          if route.key?(:guard)
            arguments = route[:guard].to_h { |key| [key, state.fetch(key)] }
            decision = operation.attribute(:callable).call(**arguments)
            return nil if false.equal?(decision)
            raise Error, "finish :#{operation.name} guard must return true or false" unless true.equal?(decision)
          end
          route.fetch(:outcome)
        end

        def complete(graph, operation, decision, outputs, ports: nil, state: nil)
          if operation.attribute?(:route)
            port = graph.execution_plan&.output || graph.operations.find(&:output?)
            return outputs.write(port.name, ports.outcome(port, operation, decision, state))
          end

          declarations = graph.operations.select(&:output?).uniq(&:name)
          names = declarations.map(&:name)
          valid = decision.is_a?(Hash) && decision.size == names.size && names.all? { |name| decision.key?(name) }
          raise Error, "finish :#{operation.name} must return nil or exactly these outputs: #{names.join(", ")}" unless valid

          declarations.each do |port|
            value = decision.fetch(port.name)
            value = ports.early_output(port, value, operation.name) if ports
            outputs.write(port.name, value)
          end
        end

        def skipped(graph, finished_by, steps)
          return [] unless finished_by

          # A bypassed producer may be declared before the winning exit.
          names = graph.operations.filter_map { |op| op.name unless op.output? || op.kind == :input }
          names - steps.map { |step| step[:node] }
        end

        def augment(report:, result:, **)
          skipped = result.finished_by ? result.explain.fetch(:skipped) : []
          report.add_section(:flow, { finished_by: result.finished_by, skipped: skipped })
        end
      end
    end
  end
end
