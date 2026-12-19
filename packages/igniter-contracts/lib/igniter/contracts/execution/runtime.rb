# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # One invocation owns all mutable state. Both schedules use the same
      # handlers, admission, observer and explanation for each operation.
      class Runtime
        def self.execute(compiled_graph, inputs:, profile:, observer: nil)
          unless compiled_graph.profile_fingerprint == profile.fingerprint
            raise ProfileMismatchError,
                  "compiled graph fingerprint #{compiled_graph.profile_fingerprint} does not match profile #{profile.fingerprint}"
          end

          new(compiled_graph, inputs, profile, observer).run
        end

        def initialize(graph, inputs, profile, observer)
          @graph = graph
          @profile = profile
          @readers = graph.execution_plan&.readers
          @observer = RuntimeObserver.wrap(observer)
          @ports = PortAdmission.new(graph, inputs) if graph.typed?
          @inputs = NamedValues.new(inputs) unless @ports
          @state = MutableNamedValues.new
          @outputs = MutableNamedValues.new
          @trace = Explanation.new(graph)
          @finished_by = nil
        end
        private_class_method :new

        def run
          plan = @graph.execution_plan
          if plan
            plan.inputs.each { |input| step(input) }
            plan.segments.each do |segment|
              segment.prepare.each { |producer| step(producer) }
              step(segment.finish, materialize: segment.materialize)
              break if @finished_by
            end
          else
            @graph.operations.each do |operation|
              step(operation)
              break if @finished_by
            end
          end

          ExecutionResult.new(
            state: @state.snapshot(typed: @graph.typed?),
            outputs: @outputs.snapshot(typed: @graph.typed?),
            finished_by: @finished_by,
            explanation: @trace.finish(@outputs, @finished_by, ports: @ports&.snapshot),
            profile_fingerprint: @profile.fingerprint,
            request_profile: @ports&.inputs.instance_of?(Contract::Request) ? @profile : nil,
            compiled_graph: @graph
          )
        end

        private

        def step(operation, materialize: nil)
          @observer&.started(operation)
          names = @readers&.[](operation.name)
          scope = SourceReads.new(@state, names) if names
          value = invoke(operation, scope)
          origin = value.first if operation.kind == :fact
          value = @ports.accept(operation, value) if @ports
          if operation.kind == :finish
            unless value.nil?
              @trace.materializing(operation, scope.entries) if scope && materialize&.any?
              materialize&.each { |producer| step(producer) }
              FlowControl.complete(@graph, operation, value, @outputs, ports: @ports, state: @state)
              @finished_by = operation.name
            end
          else
            (operation.output? ? @outputs : @state).write(operation.name, value)
          end

          @trace.record(operation, value, reads: scope&.entries)
          @observer&.completed(operation, returned: !@finished_by.nil?, origin: origin, reads: scope&.entries)
        rescue StandardError => e
          @observer&.failed(operation, e, reads: scope&.entries) do |child|
            @trace.interrupted(operation, child: child, ports: @ports&.snapshot, reads: scope&.entries)
          end
          raise
        end

        def invoke(operation, scope)
          handler = @profile.runtime_handler(operation.kind)
          arguments = @ports ? @ports.inputs_for(operation, @state) : @inputs
          options = { operation: operation, state: scope || @state, outputs: @outputs, inputs: arguments, profile: @profile }
          options[:observer] = @observer.child(operation.name) if @observer && operation.kind == :compose
          handler.call(**options, &@trace.receiver(operation))
        ensure
          scope&.close
        end
      end
    end
  end
end
