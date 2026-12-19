# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Scoped to one compute call. Only the contract's fixed vocabulary can
      # reach the trace; the candidate being rejected never enters this API.
      class DecisionEvidence
        def self.catalog(reasons)
          raise ArgumentError, "rejects: expected a non-empty hash" unless reasons.is_a?(Hash) && !reasons.empty?

          reasons.to_h do |code, text|
            raise ArgumentError, "rejection codes must be symbols" unless code.is_a?(Symbol)

            [code, Semantics.text(:rejection, text)]
          end.freeze
        end

        def initialize(operation)
          @node = operation.name
          @catalog = operation.attribute(:rejects)
          @counts = Hash.new(0)
        end

        # nil lets a filter use 'next evidence.reject(:busy)' as its only exit.
        def reject(code)
          raise Error, "undeclared rejection for compute :#{@node}" unless code.is_a?(Symbol) && @catalog.key?(code)

          @counts[code] += 1
          nil
        end

        def snapshot
          @counts.freeze.to_h do |code, count|
            [code, { count: count, description: @catalog.fetch(code) }.freeze]
          end.freeze
        end
      end
    end
  end
end
