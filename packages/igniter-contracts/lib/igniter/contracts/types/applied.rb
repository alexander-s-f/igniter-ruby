# frozen_string_literal: true

module Igniter
  module Types
    # Applied types compare by constructor and element, not by display name.
    Applied = Struct.new(:kind, :element) do
      include Check

      def initialize(kind, element)
        raise DefinitionError, "unknown type constructor" unless %i[List NonEmptyList Option].include?(kind)

        super(kind, Types.validate!(element))
        raise DefinitionError, "nested Option cannot distinguish missing values from nil" if kind == :Option && element.is_a?(Applied) && element.kind == :Option

        freeze
      end

      def initialize_copy(source)
        super
        freeze
      end

      def name
        "#{kind}[#{element.name}]"
      end

      def describe(&reference)
        { name: name.freeze, kind: { List: :list, NonEmptyList: :non_empty_list, Option: :option }.fetch(kind),
          element: (reference || NAME).call(element) }.freeze
      end

      def admit(candidate, path)
        if kind == :Option
          return nil if candidate.nil?

          return Types.admit(element, candidate, path)
        end

        return reject_at(path, :wrong_type) unless candidate.instance_of?(Array)
        return reject_at(path, :empty_list) if kind == :NonEmptyList && candidate.empty?

        candidate.each_with_index.map do |item, index|
          value = Types.admit(element, item, path + [index])
          return value if value.is_a?(Violation)

          value
        end.freeze
      end
    end
  end

  module List
    def self.[](element)
      Types::Applied.new(:List, element)
    end
  end

  module NonEmptyList
    def self.[](element)
      Types::Applied.new(:NonEmptyList, element)
    end
  end

  module Option
    def self.[](element)
      Types::Applied.new(:Option, element)
    end
  end
end
