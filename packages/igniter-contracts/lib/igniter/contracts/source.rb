# frozen_string_literal: true

require_relative "source/binding"

module Igniter
  # The adapter supplies a stable provider. One binding owns the admitted
  # fields and the cache of lazy reads, including failures.
  class Source
    class << self
      def field(name, type)
        @fields ||= {}
        declare(:field, name, type, @fields)
      end

      def fact(name, type)
        @facts ||= {}
        declare(:fact, name, type, @facts)
      end

      def fields
        seal!
        @fields
      end

      def facts
        seal!
        @facts
      end

      def bind(snapshot, **fields)
        binding = Binding.new(self, snapshot, **fields)
        return binding unless block_given?

        begin
          yield binding
        ensure
          binding.close
        end
      end

      private

      def declare(kind, name, type, target)
        raise ArgumentError, "invalid #{kind} name" unless name.is_a?(Symbol)
        raise ArgumentError, "duplicate #{kind} :#{name}" if @fields&.key?(name) || @facts&.key?(name)
        raise Types::DefinitionError, "source schema is sealed" if target.frozen?

        target[name] = Types.validate!(type)
      end

      def seal!
        return if @sealed

        (@fields ||= {}).freeze
        (@facts ||= {}).freeze
        @sealed = true
      end
    end
  end
end
