# frozen_string_literal: true

module Igniter
  module Types
    NAME = ->(type) { type.name&.freeze }

    def self.describe(type, &reference)
      validate!(type)
      return { name: type.name, kind: :native }.freeze if NATIVE.include?(type)

      type.describe(&reference)
    end

    # One index per description. Applied types compare by constructor and
    # arguments; a display name is never evidence of nominal equality.
    class Catalog
      attr_reader :definitions

      def initialize
        @references = {}
        @definitions = {}
      end

      def reference(type)
        return @references.fetch(type) if @references.key?(type)

        name = type.name
        name = "#{name || "anonymous"}##{@references.size + 1}" if !name || @definitions.key?(name)
        # Reserve before following a variant's reference to its own origin.
        @references[type] = name.freeze
        @definitions[name] = nil
        @definitions[name] = if type.is_a?(Class) && type < Igniter::Source
                               describe_source(type)
                             else
                               Types.describe(type) { |child| reference(child) }
                             end
        name
      end

      private

      def describe_source(type)
        facts = type.facts.transform_values { |fact| reference(fact) }.freeze
        shape = { name: type.name, kind: :source, facts: facts }
        shape[:fields] = type.fields.transform_values { |field| reference(field) }.freeze unless type.fields.empty?
        shape.freeze
      end
    end
  end
end
