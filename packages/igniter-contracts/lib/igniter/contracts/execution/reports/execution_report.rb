# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # A single inline invocation, not a dump of its values or a replay.
      class ExecutionReport
        attr_reader :status, :plan, :trace, :explain, :failure

        def self.capture(graph, inputs:, profile:)
          events = []
          observer = Recorder.new(events.method(:<<), [])

          begin
            result = Contracts.execute(graph, inputs: inputs, profile: profile, observer: observer)
          rescue StandardError => e
            return new(graph, events, observer.partial, e)
          end
          new(graph, events, result.explain, nil)
        end

        def initialize(graph, events, explanation, error)
          @status = error ? :failed : :completed
          @trace = events.freeze
          @explain = explanation
          @failure = describe_failure(error) if error
          @plan = Plan.new(events).build(graph)
          freeze
        end

        def success?
          status == :completed
        end

        def failure?
          !success?
        end

        def to_h
          { status: status, plan: plan, trace: trace, explain: explain, failure: failure }.freeze
        end

        private

        def describe_failure(error)
          # The first failure is the cause. Later failures are its enclosing
          # compositions, not additional attempts.
          event = trace.find { |item| item[:status] == :failed }
          admission = error.is_a?(Types::AdmissionError)
          phase = event ? :operation : :runtime
          phase = :inputs if trace.empty? && admission
          details = { phase: phase, category: admission ? :admission : :execution, error_class: error.class.name }
          details.merge!(event.slice(:path, :kind)) if event
          if admission
            violation = error.violation
            details[:violation] = violation.to_h.merge(type: violation.type&.freeze).freeze
          end
          details.freeze
        end

        # Only report runs request a partial explanation as the stack unwinds.
        # The public observer still receives just the frozen event metadata.
        class Recorder < RuntimeObserver
          attr_reader :partial

          def child(name)
            @child = super
          end

          def failed(node, error, reads: nil)
            super
            # A payload failure also fails the enclosing finish in this
            # scope. Preserve the first interruption and its child evidence.
            return if @partial

            @partial = yield @child&.partial
          end
        end
        private_constant :Recorder

        # Flatten in declaration order. Path alone is ambiguous when an
        # output reads a compute of the same name.
        class Plan
          def initialize(events)
            @terminals = {}
            @returned = {}
            events.each do |event|
              next if event[:status] == :started

              @terminals[[event[:path], event[:kind]]] = event
              @returned[event[:path][0...-1]] = true if event[:decision] == :return
            end
            @rows = []
          end

          def build(graph)
            visit(graph, [], :not_run)
            @rows.freeze
          end

          private

          def visit(graph, prefix, missing)
            returned = @returned.key?(prefix)
            graph.operations.each do |node|
              path = (prefix + [node.name]).freeze
              event = @terminals[[path, node.kind]]
              status = event ? event[:status] : missing
              status = node.output? ? :via_finish : :skipped if returned && !event
              @rows << row(node, path, status, event)

              next unless node.kind == :compose

              child_status = event && node.attributes[:invoker] ? :unobserved : :not_run
              child_status = status if %i[skipped unobserved].include?(status)
              visit(node.attribute(:compiled_graph), path, child_status)
            end
          end

          def row(node, path, status, event)
            data = { node: node.name, kind: node.kind, path: path, status: status }
            data[:depends_on] = node.attribute(:depends_on) if node.attribute?(:depends_on)
            data[:decision] = event[:decision] if event && event[:decision]
            data[:origin] = event[:origin] if event && event[:origin]
            data[:reads] = event[:reads] if event && event[:reads]
            if node.attribute?(:port_type)
              data[:type] = node.attribute(:port_type).name&.freeze
              bindings = node.input_bindings
              data[:bindings] = bindings if bindings
            elsif node.kind == :finish && node.attribute?(:source_paths)
              data[:bindings] = node.attribute(:route).fetch(:inputs)
            end
            data.freeze
          end
        end
        private_constant :Plan
      end
    end
  end
end
