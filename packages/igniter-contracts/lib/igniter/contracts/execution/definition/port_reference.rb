# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Definition-time syntax only. No reference or builder survives on a bound edge.
      class PortReference
        CaseSet = Struct.new(:port, :tags)

        attr_reader :path

        def initialize(scope, path)
          @scope = scope
          @path = path.freeze
          freeze
        end

        def belongs_to?(scope)
          @scope.equal?(scope)
        end

        def [](field)
          raise ArgumentError, "port fields must be symbols" unless field.is_a?(Symbol)

          self.class.new(@scope, path + [field])
        end

        def in(*tags)
          raise ArgumentError, "in does not accept a block" if block_given?
          return self[:in] if tags.empty?

          valid = tags.size >= 2 && tags.all?(Symbol) && tags.uniq == tags
          raise ArgumentError, "in expects two or more distinct case symbols; use .is for a single case" unless valid

          CaseSet.new(self, tags.freeze).freeze
        end

        private

        def initialize_copy(source)
          super
          freeze
        end

        def method_missing(name, *args, &block)
          return self[name] if args.empty? && !block && field_name?(name)

          super
        end

        def respond_to_missing?(name, include_private = false)
          field_name?(name) || super
        end

        def field_name?(name)
          # Don't claim Ruby coercion hooks (to_ary, to_hash, to_proc, ...).
          name.match?(/\A[a-z_]\w*\z/) && !name.start_with?("to_")
        end
      end
    end
  end
end
