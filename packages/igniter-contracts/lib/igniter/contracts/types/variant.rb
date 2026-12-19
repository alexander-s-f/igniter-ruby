# frozen_string_literal: true

module Igniter
  class Variant < Type
    include Types::Value

    Case = Struct.new(:tag, :description, :fields, :origin, keyword_init: true)

    class << self
      def case_of(tag, description, **fields)
        editable!
        fields.each { |key, type| validate_field!(key, type) }
        descriptor = Case.new(tag: tag, description: String.new(description).freeze,
                              fields: fields.freeze, origin: self)
        register_case(descriptor.freeze)
      end

      def group(name, tags)
        editable!
        raise Types::DefinitionError, "invalid group name" unless name.is_a?(Symbol)
        raise Types::DefinitionError, "duplicate case or group #{name}" if taken?(name)

        valid = tags.is_a?(Array) && !tags.empty? && tags.uniq == tags
        raise Types::DefinitionError, "group :#{name} requires a nonempty list of distinct cases" unless valid

        unknown = tags - (@variants || {}).keys
        raise Types::DefinitionError, "group :#{name} has unknown cases: #{unknown.inspect}" unless unknown.empty?

        (@groups ||= {})[name] = tags.dup.freeze
      end

      def groups
        seal!
        @groups
      end

      def cases_from(source, only:)
        editable!
        raise Types::DefinitionError, "expected another variant" unless source.is_a?(Class) && source < Variant && source != self

        only = source.groups.fetch(only, [only]) if only.is_a?(Symbol)
        raise Types::DefinitionError, "expected an explicit case list" unless only.is_a?(Array) && !only.empty?
        raise Types::DefinitionError, "duplicate imported case" unless only.uniq == only && only.none? { |tag| taken?(tag) }

        descriptors = only.map do |tag|
          descriptor = source.variants.fetch(tag) { raise Types::DefinitionError, "unknown source case #{tag}" }
          raise Types::DefinitionError, "cannot import a case with fields" unless descriptor.fields.empty?

          descriptor
        end
        descriptors.each do |descriptor|
          register_case(descriptor)
          (@imports ||= {})[descriptor.tag] = source
        end
      end

      def imports?(source, tag)
        seal!
        @imports.fetch(tag, nil).equal?(source)
      end

      def variants
        seal!
        @variants
      end

      private

      def taken?(name)
        @variants&.key?(name) || @groups&.key?(name)
      end

      def register_case(descriptor)
        tag = descriptor.tag
        raise Types::DefinitionError, "invalid case tag" unless tag.is_a?(Symbol)

        @variants ||= {}
        raise Types::DefinitionError, "duplicate case or group #{tag}" if taken?(tag)

        @variants[tag] = descriptor
        define_singleton_method(tag) { tag } unless respond_to?(tag, true)
      end

      def validate_definition!
        raise Types::DefinitionError, "variant needs cases" unless @variants

        @variants.freeze
        (@groups ||= {}).freeze
        (@imports ||= {}).freeze
      end

      def construct(candidate, path)
        return reject_at(path + [:tag], :missing_field) unless candidate.key?(:tag)

        tag = candidate.fetch(:tag)
        descriptor = @variants[tag]
        return reject_at(path + [:tag], :unknown_tag) unless descriptor

        values = Types.admit_fields(self, descriptor.fields, candidate.except(:tag), path + [tag])
        return values if values.is_a?(Types::Violation)

        new({ tag: tag }.merge(values))
      end

      def shape(&reference)
        cases = @variants.transform_values do |descriptor|
          { description: descriptor.description, origin: yield(descriptor.origin),
            fields: descriptor.fields.transform_values(&reference).freeze }.freeze
        end
        { variants: cases.freeze, groups: @groups }
      end
    end
  end
end
