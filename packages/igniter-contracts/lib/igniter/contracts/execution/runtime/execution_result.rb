# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      class ExecutionResult
        attr_reader :state, :outputs, :profile_fingerprint, :compiled_graph, :finished_by, :request_profile

        def initialize(state:, outputs:, profile_fingerprint:, compiled_graph:, finished_by: nil, explanation: nil, request_profile: nil)
          @request_profile = request_profile
          @explanation = explanation
          @finished_by = finished_by
          @state = state
          @outputs = outputs
          @profile_fingerprint = profile_fingerprint
          @compiled_graph = compiled_graph
          freeze
        end

        def explain
          @explanation
        end

        def output(name)
          outputs.fetch(name.to_sym)
        end

        def to_h
          result = {
            state: state.to_h,
            outputs: outputs.to_h,
            profile_fingerprint: profile_fingerprint,
            compiled_graph: compiled_graph.to_h
          }
          result[:finished_by] = finished_by if finished_by
          result
        end
      end
    end
  end
end
