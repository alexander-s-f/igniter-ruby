# frozen_string_literal: true

module Igniter
  # The adapter supplies a stable provider. One binding owns the admitted
  # fields and the cache of lazy reads, including failures.
  class Source
    class << self
      def field(name, type)
        declare(:field, name, type, @fields ||= {})
      end

      def fact(name, type)
        declare(:fact, name, type, @facts ||= {})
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

    class Binding
      attr_reader :schema

      def initialize(schema, snapshot, **fields)
        @schema = schema
        @snapshot = snapshot
        # Capture immutable values now, but report a violation at the actual
        # input path, before the first step of any consuming graph.
        @fields = Types.admit_fields(schema, schema.fields, fields, []).freeze
        @reads = {}
      end

      def close
        @snapshot = nil
        @fields = nil
        @reads.clear
      end

      def closed? = @snapshot.nil?

      def inspect = "#<source #{schema.name}>"
      alias to_s inspect

      def validate!(path = nil)
        raise Contracts::Error, "closed source binding" if closed?
        return unless @fields.is_a?(Types::Violation)
        raise Types::AdmissionError, @fields unless path

        violation = @fields.dup
        violation.path = (path + violation.path).freeze
        raise Types::AdmissionError, violation.freeze
      end

      def field(name)
        validate!
        @fields.fetch(name)
      end

      def read(name)
        validate!

        type = schema.facts.fetch(name)
        if @reads.key?(name)
          entry = @reads.fetch(name)
          raise Contracts::Error, "recursive fact :#{name}" unless entry
          raise entry.last if entry.first == :failed

          return [:reused, entry.last]
        end

        @reads[name] = nil
        begin
          value = Types.admit(type, @snapshot.public_send(name), [name])
          raise Types::AdmissionError, value if value.is_a?(Types::Violation)

          @reads[name] = [:read, value].freeze
        rescue StandardError => e
          @reads[name] = [:failed, e].freeze
          raise
        end
      end
    end
  end
end
