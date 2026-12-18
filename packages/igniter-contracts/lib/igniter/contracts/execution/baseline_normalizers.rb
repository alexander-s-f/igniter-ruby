# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      module BaselineNormalizers
        module_function

        def normalize_operation_attributes(operations:, profile: nil) # rubocop:disable Lint/UnusedMethodArgument
          operations.map do |operation|
            attributes = operation.attributes
            next operation unless attributes.key?(:depends_on) || attributes.key?(:rejects)

            normalized_attributes = attributes.dup
            dependencies = Array(attributes[:depends_on]).map(&:to_sym)
            normalized_attributes[:depends_on] = dependencies.freeze if attributes.key?(:depends_on)
            if attributes.key?(:rejects)
              raise ArgumentError, "rejects: requires a compute node" unless operation.kind == :compute

              keywords = attributes.fetch(:inputs, dependencies)
              raise ArgumentError, "compute :#{operation.name} reserves evidence: for rejects:" if keywords.include?(:evidence)

              normalized_attributes[:rejects] = DecisionEvidence.catalog(attributes[:rejects])
            end

            operation.with_attributes(normalized_attributes)
          end
        end
      end
    end
  end
end
