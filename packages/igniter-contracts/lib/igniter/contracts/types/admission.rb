# frozen_string_literal: true

module Igniter
  module Types
    class DefinitionError < ArgumentError; end

    class AdmissionError < Contracts::Error
      attr_reader :violation

      def initialize(violation)
        @violation = violation
        super("#{violation.type}: #{violation.rule || violation.code} at #{violation.path.inspect}")
      end
    end

    Violation = Struct.new(:type, :path, :code, :rule, keyword_init: true)

    class Admission
      attr_reader :value, :violation

      def initialize(type, result)
        @type = type
        if result.is_a?(Violation)
          @violation = result
        else
          @value = result
        end
        freeze
      end

      def success?
        violation.nil?
      end

      def failure?
        !success?
      end

      def value!
        raise AdmissionError, violation if failure?

        value
      end

      def explain
        { type: @type, success: success?, violation: violation&.to_h }
      end
    end

    module Check
      def check(candidate)
        Admission.new(name, admit(candidate, []))
      end

      private

      def reject_at(path, code, rule = nil)
        Violation.new(type: name, path: path.freeze, code: code, rule: rule).freeze
      end
    end

    NATIVE = [String, Symbol, Integer, Float, Time, TrueClass, FalseClass].freeze

    def self.validate!(type)
      return type if NATIVE.include?(type) || type.is_a?(Applied) || type.is_a?(MapType)
      return type.seal! if type.is_a?(Class) && type < Type

      raise DefinitionError, "expected a scalar, collection, dictionary, record, variant or applied type"
    end

    def self.admit_fields(owner, fields, candidate, path)
      missing = fields.keys.find { |key| !candidate.key?(key) }
      if missing
        return Violation.new(type: owner.name, path: (path + [missing]).freeze, code: :missing_field).freeze
      end
      if fields.size != candidate.size
        return Violation.new(type: owner.name, path: path.freeze, code: :unexpected_field).freeze
      end

      fields.to_h do |key, type|
        value = admit(type, candidate.fetch(key), path + [key])
        return value if value.is_a?(Violation)

        [key, value]
      end
    end

    def self.admit(type, candidate, path)
      return type.admit(candidate, path) unless NATIVE.include?(type)
      return Violation.new(type: type.name, path: path.freeze, code: :wrong_type).freeze unless candidate.instance_of?(type)

      case candidate
      when String then String.new(candidate).freeze
      when Time then candidate.dup.freeze
      else candidate
      end
    end
  end
end
