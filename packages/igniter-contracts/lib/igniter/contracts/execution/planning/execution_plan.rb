# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Immutable schedule shared by invocations, not a record of a particular run.
      class ExecutionPlan
        Segment = Struct.new(:finish, :prepare, :materialize) do
          def to_h
            { finish: finish.name, prepare: prepare.map(&:name).freeze, materialize: materialize.map(&:name).freeze }.freeze
          end
        end

        attr_reader :inputs, :output, :segments, :readers

        def self.compile(output, operations)
          return unless supported?(operations)

          new(output, operations)
        end

        # A composed graph is one producer. Never hide effects or unfamiliar
        # operations behind a typed child, even if its result looks unused.
        def self.supported?(operations)
          value_graph?(operations, routed_only: true)
        end

        # Prepared requests can also run a linear graph with ordinary early
        # exits. Only a routed finish can participate in segment planning.
        def self.value_graph?(operations, seen = {}.compare_by_identity, routed_only: false)
          return true if seen.key?(operations)

          seen[operations] = true
          operations.all? do |op|
            case op.kind
            when :input, :fact, :compute, :const, :output then true
            when :finish then !routed_only || op.attribute?(:route)
            when :compose then !op.attributes[:invoker] && value_graph?(op.attribute(:compiled_graph).operations, seen, routed_only: routed_only)
            else false
            end
          end
        end

        def initialize(output, operations)
          @inputs = operations.select { |op| op.kind == :input }.freeze
          @readers = SourcePorts.readers(operations)
          @output = output
          demand = Demand.new(operations)
          @segments = operations.filter_map do |finish|
            next unless finish.kind == :finish

            check, payload = OutcomePlan.roots(finish, finish.attribute(:route))
            prepare = demand.steps(check)
            # Only checks lie on the continuing path. Payload work belongs
            # exclusively to the returning branch and must not leak to a miss.
            demand.remember(prepare)
            Segment.new(finish, prepare, demand.steps(payload)).freeze
          end.freeze
          freeze
        end
        private_class_method :new

        def to_h
          plan = { output: output.name, segments: segments.map(&:to_h).freeze }
          plan[:readers] = readers unless readers.empty?
          plan.freeze
        end

        class Demand
          def initialize(operations)
            @operations = operations
            @available = {}
            @positions = {}
            operations.each_with_index do |op, index|
              @available[op.name] = true if op.kind == :input
              @positions[op.name] = index unless op.output?
            end
          end

          def remember(steps)
            steps.each { |op| @available[op.name] = true }
          end

          # Typed validation already requires producers before consumers.
          # Walk only the required subgraph, using that stable topological order.
          def steps(roots)
            pending = roots.dup
            needed = {}
            until pending.empty?
              name = pending.pop
              next if @available.key?(name) || needed.key?(name)

              index = @positions.fetch(name)
              needed[name] = index
              pending.concat(@operations[index].attributes.fetch(:depends_on, []))
            end
            needed.values.sort.map { |index| @operations[index] }.freeze
          end
        end
        private_constant :Demand
      end
    end
  end
end
