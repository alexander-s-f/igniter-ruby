# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Both forms of typed compute use Ruby keyword arguments. Never execute
      # the implementation or inspect a default value to discover an edge.
      class CallableSignature
        attr_reader :required

        def initialize(callable)
          signature = callable.is_a?(Proc) || callable.is_a?(Method) ? callable : callable.method(:call)
          @parameters = signature.parameters
          @required = @parameters.filter_map { |kind, key| key if kind == :keyreq }
          @optional = @parameters.filter_map { |kind, key| key if kind == :key }
        end

        def ambiguous
          keys = @optional.dup
          keys << :** if @parameters.assoc(:keyrest)
          keys << :* if @parameters.assoc(:rest)
          keys
        end

        def mismatches(keys)
          missing = @required - keys
          unexpected = @parameters.assoc(:keyrest) ? [] : keys - @required - @optional
          positional = @parameters.filter_map { |kind, key| key || :anonymous if %i[req opt].include?(kind) }
          { missing: missing.freeze, unexpected: unexpected.freeze, positional: positional.freeze }.reject { |_, names| names.empty? }
        end
      end
    end
  end
end
