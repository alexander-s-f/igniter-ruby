# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # The block either describes outcomes or routes them. The parent builder
      # owns the ports, the profile's finish keyword and the operation order.
      class OutputScope
        def initialize(builder, name)
          @builder = builder
          @name = name
          @entries = {}
        end

        def declare(&block)
          instance_eval(&block)
          return if @routed
          raise ArgumentError, "output :#{@name} requires at least one outcome or finish" if @entries.empty?

          @builder.semantics.outcomes(@name, @entries)
        end

        def port(name)
          @builder.port(name)
        end

        def finish(name, *selectors, **options, &guard)
          raise ArgumentError, "cannot mix outcome and finish in output :#{@name}" unless @entries.empty?
          raise ArgumentError, "output :#{@name} cannot use raw finish" if options.key?(:depends_on) || options.key?(:call)
          raise ArgumentError, "cannot mix flat and scoped finishes for output :#{@name}" if mixed_exits?

          # Even a bare scoped terminal is typed, never a legacy hash exit.
          options[:outcome] = name.to_sym if selectors.empty? && options.empty?
          @builder.finish(name, *selectors, **options, &guard)
          @routed = true
        end

        def outcome(code, description, via: nil)
          raise ArgumentError, "cannot mix outcome and finish in output :#{@name}" if @routed
          raise ArgumentError, "outcome code must be a symbol" unless code.is_a?(Symbol)
          raise ArgumentError, "duplicate outcome :#{code}" if @entries.key?(code)
          raise ArgumentError, "via must name a finish node" unless via.nil? || via.is_a?(Symbol)

          entry = { description: Semantics.text(:outcome, description) }
          entry[:via] = via if via
          @entries[code] = entry.freeze
        end

        private

        def mixed_exits?
          !@routed && @builder.operations.any? { |op| op.kind == :finish }
        end

        # Diagnose forbidden keywords without advertising any dynamic methods.
        def method_missing(name, ...) # rubocop:disable Style/MissingRespondToMissing
          return super unless @builder.profile.dsl_keywords.key?(name)

          raise UnknownDslKeywordError, "#{name} is not allowed inside output :#{@name}"
        end
      end
    end
  end
end
