# frozen_string_literal: true

module Igniter
  class Contract
    # Capture the exact program and admitted input values together. A source is
    # borrowed, not copied; its owner can still close it between build and run.
    class Request < Contracts::Execution::PortValues
      attr_reader :contract, :graph, :profile

      def initialize(contract, profile, raw)
        @contract = contract
        @profile = profile
        @graph = contract.compile(profile: profile)
        supported = graph.typed? && (graph.execution_plan || Contracts::Execution::ExecutionPlan.value_graph?(graph.operations))
        raise Contracts::Error, "build requires a typed value graph without inline effects or custom handlers" unless supported

        admitted = Contracts::Execution::PortAdmission.new(graph, raw).inputs
        super(admitted.to_h)
      end

      def inputs = to_h.freeze
      def describe = graph.describe.merge(contract: contract.name).freeze
      def inspect = "#<contract request #{contract.name}>"

      private

      def initialize_copy(_source)
        raise TypeError, "contract requests cannot be copied"
      end
    end
  end
end
