# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      CompiledGraph = Struct.new(:operations, :profile_fingerprint, :semantics, keyword_init: true) do
        attr_reader :routes, :execution_plan

        def initialize(operations:, profile_fingerprint:, semantics: nil)
          frozen_operations = operations.freeze
          @typed = operations.any? { |op| op.attribute?(:port_type) }
          output = operations.find { |op| op.output? && op.attribute?(:routed_outcomes) }
          if output
            @routes = output.attribute(:routes)
            @execution_plan = ExecutionPlan.compile(output, frozen_operations)
            outcomes = { output.name => output.attribute(:routed_outcomes) }.freeze
            semantics = (semantics || Semantics.new.snapshot).merge(outcomes: outcomes).freeze
          end
          super(operations: frozen_operations, profile_fingerprint: profile_fingerprint, semantics: semantics)
          freeze
        end

        def typed?
          @typed
        end

        def describe
          catalog = Types::Catalog.new
          description = describe_graph(catalog)
          description[:types] = catalog.definitions.freeze unless catalog.definitions.empty?
          description.freeze
        end

        def describe_graph(catalog)
          children = {}
          rejections = {}
          operations.each do |op|
            rejections[op.name] = op.attribute(:rejects) if op.kind == :compute && op.attribute?(:rejects)
            child = op.attributes[:compiled_graph]
            children[op.name] = child.describe_graph(catalog).freeze if child.is_a?(CompiledGraph)
          end
          description = (semantics || Semantics.new.snapshot).merge(
            inputs: operations.select { |op| op.kind == :input }.map(&:name).freeze,
            outputs: operations.select(&:output?).map(&:name).freeze,
            children: children.freeze,
            rejections: rejections.freeze
          )
          description.merge!(TypedPorts.describe(operations, catalog)) if typed?
          description[:routes] = routes if routes
          description[:execution_plan] = execution_plan.to_h if execution_plan
          description
        end
        protected :describe_graph

        def to_h
          result = {
            operations: StructuredDump.dump(operations),
            profile_fingerprint: profile_fingerprint
          }
          result[:semantics] = semantics if semantics
          result
        end
      end
    end
  end
end
