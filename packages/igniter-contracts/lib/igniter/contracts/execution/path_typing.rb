# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # A failed projection in declaration order may be valid at first use.
      # Only revisit that obligation on an otherwise validated, plannable graph.
      class PathTyping
        Demand = Struct.new(:index, :finish, :phase)

        def self.resolve(operations, findings)
          return [operations, findings] if findings.empty? || !findings.all?(TypedPorts::UnprovenProjection)

          output = operations.find { |op| op.output? && op.attribute?(:routed_outcomes) }
          plan = ExecutionPlan.compile(output, operations) if output
          return [operations, findings] unless plan

          new(plan).validate(operations)
        end

        def initialize(plan)
          @plan = plan
          @demands = {}
          # Only a miss continues, and it can only subtract cases. A proof
          # at first demand therefore covers every subsequent demand.
          plan.segments.each_with_index do |segment, index|
            check = Demand.new(index, segment.finish.name, :prepare)
            payload = Demand.new(index, segment.finish.name, :materialize)
            segment.prepare.each { |op| @demands[op.name] ||= check }
            segment.materialize.each { |op| @demands[op.name] ||= payload }
            @demands[segment.finish.name] = payload
          end
        end

        def validate(operations)
          ordered = schedule(operations)
          findings = TypedPorts.new.validate(ordered)
          [ordered, findings.map { |error| locate(error) }]
        end

        private

        def locate(error)
          demand = @demands[error.subjects.first]
          return error unless demand && error.is_a?(TypedPorts::UnprovenProjection)

          detail = "demanded by finish :#{demand.finish} (#{demand.phase}); remaining: #{error.metadata.fetch(:remaining).join(", ")}"
          ValidationFinding.new(code: error.code, subjects: error.subjects, message: "#{error.message}; #{detail}",
                                metadata: error.metadata.merge(finish: demand.finish, phase: demand.phase))
        end

        # The linear runtime must not read a field before the proof either.
        # Retain unused declarations at their original stage, including their
        # dependencies. Within each stage preserve the validated producer order.
        def schedule(operations)
          stages = {}
          index = 0
          producers = operations.reject { |op| op.output? || op.kind == :finish }
          operations.each do |op|
            if op.kind == :finish
              index += 1
            elsif !op.output?
              stages[op.name] = @demands[op.name]&.index || index
            end
          end
          producers.reverse_each do |op|
            op.attributes.fetch(:depends_on, []).each do |source|
              next unless stages.fetch(source) > stages.fetch(op.name)

              stages[source] = stages.fetch(op.name)
              @demands.delete(source) # An unused eager consumer needs this value even earlier.
            end
          end
          groups = producers.group_by { |op| stages.fetch(op.name) }
          @plan.segments.each_with_index.flat_map do |segment, stage|
            groups.fetch(stage, []) << segment.finish
          end << @plan.output
        end
      end
    end
  end
end
