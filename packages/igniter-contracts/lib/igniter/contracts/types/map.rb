# frozen_string_literal: true

module Igniter
  module Types
    # Like Applied, equality includes the declarations themselves, not their names.
    MapType = Struct.new(:key_type, :value_type) do
      include Check

      def initialize(key, value)
        key = Types.validate!(key)
        supported = NATIVE.include?(key) || (key.is_a?(Class) && (key < Scalar || key < Record))
        raise DefinitionError, "map keys must be native values, scalars or records" unless supported

        super(key, Types.validate!(value))
        freeze
      end

      def initialize_copy(source)
        super
        freeze
      end

      def name
        "Map[#{key_type.name}, #{value_type.name}]"
      end

      def describe(&reference)
        reference ||= NAME
        { name: name.freeze, kind: :map, key: reference.call(key_type), value: reference.call(value_type) }.freeze
      end

      def admit(candidate, path)
        return reject_at(path, :wrong_type) unless candidate.instance_of?(Hash)

        result = {}
        result.compare_by_identity if key_type < Record
        candidate.each_pair.with_index do |(key, value), index|
          key_path = path + [index, :key]
          checked = admit_key(key, key_path)
          return checked if checked.is_a?(Violation)
          return reject_at(key_path, :duplicate_key) if result.key?(checked)

          entry = Types.admit(value_type, value, path + [index, :value])
          return entry if entry.is_a?(Violation)

          result[checked] = entry
        end
        result.freeze
      end

      private

      def admit_key(key, path)
        # Constructing a record here would make a key the caller cannot look up.
        return Types.admit(key_type, key, path) unless key_type < Record && !key.instance_of?(key_type)

        Violation.new(type: key_type.name, path: path.freeze, code: :unadmitted_key).freeze
      end
    end
  end

  module Map
    def self.[](key, value)
      Types::MapType.new(key, value)
    end
  end
end
