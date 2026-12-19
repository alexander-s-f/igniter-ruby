# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      class EffectResult
        attr_reader :status, :receipt, :report

        def initialize(effect, receipt: nil, failure: nil)
          @receipt = receipt
          @status = failure ? :indeterminate : :completed
          @report = { effect: effect.name, status: status, failure: failure }.freeze
          freeze
        end
      end
    end
  end
end
