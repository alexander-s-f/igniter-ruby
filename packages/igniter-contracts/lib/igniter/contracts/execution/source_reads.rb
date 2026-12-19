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
          @ports.include?(name) ? Reader.new(self, name, value.schema) : value
        end

        # One compute may bind both search and search.zip. The projection
        # starts at the admitted port, never at the temporary Ruby reader.
        def projection_root(name)
          @state.fetch(name)
        end

        def read(name, key)
          raise Error, "expired source reader :#{name}" unless @state

          binding = @state.fetch(name)
          return binding.field(key) if binding.schema.fields.key?(key)

          begin
            origin, value = binding.read(key)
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
          def initialize(scope, name, schema)
            @scope = scope
            @name = name
            @schema = schema
            freeze
          end

          def [](key)
            raise KeyError, "unknown source member on :#{@name}" unless declared?(key)

            @scope.read(@name, key)
          end

          def inspect = "#<source reader :#{@name}>"

          private

          def declared?(key)
            @schema.fields.key?(key) || @schema.facts.key?(key)
          end

          def method_missing(name, *args, &block)
            return super unless args.empty? && !block && declared?(name)

            @scope.read(@name, name)
          end

          def respond_to_missing?(name, include_private = false)
            declared?(name) || super
          end
        end
        private_constant :Reader
      end
    end
  end
end
