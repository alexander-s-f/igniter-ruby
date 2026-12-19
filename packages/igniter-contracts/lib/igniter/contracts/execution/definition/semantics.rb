# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Definition-time metadata. Never evaluate a node to describe it.
      class Semantics
        def self.text(kind, value)
          raise ArgumentError, "#{kind} requires non-empty text" unless value.is_a?(String) && !value.strip.empty?

          value.dup.freeze
        end

        def initialize
          @rules = {}
          @observations = {}
          @outcomes = {}
        end

        def purpose(description)
          raise ArgumentError, "duplicate purpose" if @purpose

          @purpose = self.class.text(:purpose, description)
        end

        def rule(node, description, observe: nil)
          raise ArgumentError, "duplicate rule :#{node}" if @rules.key?(node.to_sym)
          raise ArgumentError, "observe: only supports :count" unless observe.nil? || observe == :count

          @observations[node.to_sym] = observe if observe
          @rules[node.to_sym] = self.class.text(:rule, description)
        end

        def outcomes(output, entries)
          raise ArgumentError, "duplicate outcomes for :#{output}" if @outcomes.key?(output.to_sym)

          @outcomes[output.to_sym] = entries.freeze
        end

        def snapshot
          { purpose: @purpose, rules: @rules.freeze, outcomes: @outcomes.freeze, observations: @observations.freeze }.freeze
        end

        def validate(operations)
          nodes = operations.reject(&:output?).map(&:name)
          findings = (@rules.keys - nodes).map do |name|
            ValidationFinding.new(code: :unknown_rule_node, subjects: [name],
                                  message: "rule :#{name} does not name a graph node")
          end
          exits = operations.select { |op| op.kind == :finish }.map(&:name)
          if @outcomes.any? && operations.any? { |op| op.output? && op.attribute?(:routed_outcomes) }
            findings << ValidationFinding.new(code: :duplicate_outcome_definition,
                                              message: "typed finish derives outcomes from the variant; remove the output block")
          end
          @outcomes.each do |output, entries|
            entries.each do |code, entry|
              via = entry[:via]
              next if via.nil? || exits.include?(via)

              findings << ValidationFinding.new(code: :unknown_outcome_exit, subjects: [output, code, via],
                                                message: "outcome #{output}.#{code} refers to unknown finish :#{via}")
            end
          end
          findings
        end
      end
    end
  end
end
