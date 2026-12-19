# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      module InlineExecutor
        module_function

        def call(invocation:)
          options = { inputs: invocation.inputs, profile: invocation.profile }
          options[:observer] = invocation.observer unless invocation.observer.nil?
          invocation.runtime.execute(invocation.compiled_graph, **options)
        end
      end
    end
  end
end
