# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # A view of state for one Ruby call. Never replace the binding in graph
      # state: child contracts and static projections still need the original.
      class SourceReads
        attr_reader :entries

        def initialize(state, ports)
          @state = state
          @ports = ports
          @entries = []
        end

        def fetch(name)
          value = @state.fetch(name)
          @ports.include?(name) ? Reader.new(self, name, value.schema.facts) : value
        end

        def read(name, key)
          raise Error, "expired source reader :#{name}" unless @state

          begin
            origin, value = @state.fetch(name).read(key)
            value
          ensure
            @entries << { path: [name, key].freeze, origin: origin || :failed }.freeze
          end
        end

        def close
          @state = nil
          @entries.freeze
        end

        class Reader
          def initialize(scope, name, facts)
            @scope = scope
            @name = name
            @facts = facts
            freeze
          end

          def [](key)
            raise KeyError, "unknown fact on :#{@name}" unless @facts.key?(key)

            @scope.read(@name, key)
          end

          def inspect = "#<source reader :#{@name}>"

          private

          def method_missing(name, *args, &block)
            return super unless args.empty? && !block && @facts.key?(name)

            self[name]
          end

          def respond_to_missing?(name, include_private = false)
            @facts.key?(name) || super
          end
        end
        private_constant :Reader
      end
    end
  end
end
