# frozen_string_literal: true

module Igniter
  # The adapter owns a stable snapshot. A binding owns just its inline
  # reads, including failures; no state is cached on the provider or graph.
  class Source
    class << self
      def fact(name, type)
        raise ArgumentError, "invalid fact name" unless name.is_a?(Symbol)
        raise ArgumentError, "duplicate fact :#{name}" if (@facts ||= {}).key?(name)

        @facts[name] = Types.validate!(type)
      end

      def facts
        (@facts ||= {}).freeze
      end

      def bind(snapshot)
        facts # Seal the schema before issuing a binding.
        binding = Binding.new(self, snapshot)
        return binding unless block_given?

        begin
          yield binding
        ensure
          binding.close
        end
      end
    end

    class Binding
      attr_reader :schema

      def initialize(schema, snapshot)
        @schema = schema
        @snapshot = snapshot
        @reads = {}
      end

      def close
        @snapshot = nil
        @reads.clear
      end

      def closed? = @snapshot.nil?

      def inspect = "#<source #{schema.name}>"
      alias to_s inspect

      def read(name)
        raise Contracts::Error, "closed source binding" if closed?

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
