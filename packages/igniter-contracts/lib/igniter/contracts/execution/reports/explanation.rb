# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # One recorder per inline invocation. Retain descriptions and bounded
      # observations, never node values, application objects or child states.
      class Explanation
        def initialize(graph)
          @graph = graph
          @semantics = graph.semantics || {}
          @steps = []
        end

        # Handlers can forward a child explanation or declared rejection totals.
        # Never infer evidence from the plan when a handler didn't report it.
        def receiver(operation)
          @detail = nil
          return unless operation.kind == :compose || (operation.kind == :compute && operation.attribute?(:rejects))

          ->(detail) { @detail = detail }
        end

        def record(operation, value, reads: nil)
          return if operation.output?

          rule = @semantics.dig(:rules, operation.name)
          return if operation.kind == :input && !rule

          step = { node: operation.name, kind: operation.kind, status: :done }
          step[:reads] = reads if reads
          step[:rule] = rule if rule
          step[:child] = @detail if operation.kind == :compose && @detail
          step[:rejections] = @detail if operation.kind == :compute && @detail
          step[:status] = value.nil? ? :pass : :return if operation.kind == :finish
          observe_count(step, value) if @semantics.dig(:observations, operation.name) == :count
          @steps << step.freeze
        end

        # The first payload failure seals the partial explanation before the
        # finish unwinds. Remember where its guard actually read the source.
        def materializing(operation, reads)
          @guard = [@steps.length, operation, reads]
        end

        # Unwind a failed local composition from the leaf up. Only a completed
        # graph can resolve an outcome or claim it skipped nodes by choice.
        def interrupted(operation, child:, ports:, reads: nil)
          if @guard && operation.kind != :finish
            index, guard, guard_reads = @guard
            @steps.insert(index, failed_step(guard, nil, guard_reads))
          end
          @steps << failed_step(operation, child, reads)
          snapshot({}, nil, ports)
        end

        def failed_step(operation, child, reads)
          failed = { node: operation.name, kind: operation.kind, status: :failed }
          failed[:reads] = reads if reads
          rule = @semantics.dig(:rules, operation.name) unless operation.output?
          failed[:rule] = rule if rule
          failed[:child] = child if child
          failed.freeze
        end
        private :failed_step

        def finish(outputs, finished_by, ports: nil)
          outcomes = @semantics.fetch(:outcomes, {}).to_h do |name, entries|
            [name, resolve(entries, outputs.fetch(name), finished_by).freeze]
          end
          snapshot(outcomes, finished_by, ports)
        end

        private

        def snapshot(outcomes, finished_by, ports)
          explanation = {
            purpose: @semantics[:purpose], outcomes: outcomes.freeze,
            finished_by: finished_by, steps: @steps.freeze,
            skipped: FlowControl.skipped(@graph, finished_by, @steps).freeze
          }
          explanation[:ports] = ports if ports
          explanation.freeze
        end

        # Do not dispatch count/size to an application collection or lazy query.
        def observe_count(step, value)
          case value
          when Array then step[:count] = Array.instance_method(:length).bind_call(value)
          when Hash then step[:count] = Hash.instance_method(:length).bind_call(value)
          end
        end

        def resolve(entries, code, finished_by)
          if @graph.routes
            tag = Types::Value.field(code, :tag)
            return entries.fetch(tag).merge(code: tag, status: :matched, via: finished_by)
          end

          # Avoid invoking even is_a? or hash on arbitrary output objects.
          entry = entries[code] if Symbol === code # rubocop:disable Style/CaseEquality
          return { status: :undeclared } unless entry
          return { code: code, status: :exit_mismatch, expected_via: entry[:via] } unless entry[:via] == finished_by

          { code: code, status: :matched, description: entry[:description] }
        end
      end
    end
  end
end
