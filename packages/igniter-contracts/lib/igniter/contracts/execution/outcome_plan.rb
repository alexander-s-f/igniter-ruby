# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Resolve the single result declaration before walking exits in source order.
      # The case table is also the source of Describe and Explain.
      class OutcomePlan
        def self.resolve(operations, findings)
          exits = operations.select { |node| node.kind == :finish }
          return operations if exits.empty?

          outputs = operations.select(&:output?)
          explicit = exits.any? { |node| node.attribute?(:from) || node.attribute?(:outcome) }
          variant = outputs.one? && variant?(outputs.first.attributes[:port_type])
          supplied = outputs.one? && operations.any? { |node| !node.output? && node.name == outputs.first.name }
          return operations unless explicit || (variant && !supplied)

          unless variant && !supplied
            findings << FlowControl.issue(exits.first, "typed exits require one variant output without a separate producer")
            return operations
          end
          new(outputs.first, findings).resolve(operations)
        rescue Types::DefinitionError => e
          findings << FlowControl.issue(exits.first, e.message)
          operations
        end

        def self.variant?(type)
          type.is_a?(Class) && type < Igniter::Variant
        end

        def initialize(output, findings)
          @output = output
          @cases = output.attribute(:port_type).variants
          @findings = findings
          @sources = {}
          @routes = {}
          @outcomes = {}
        end

        def resolve(operations)
          resolved = operations.map do |node|
            next node if node.output?

            issue(node, "cannot follow terminal finish :#{@terminal}") if @terminal
            if node.kind == :finish
              resolve_exit(node)
            else
              @sources[node.name] = node.attributes[:port_type]
              node
            end
          end

          issue(@output, "requires an unconditional terminal finish") unless @terminal
          missing = @cases.keys - @outcomes.keys
          issue(@output, "unrouted cases: #{missing.join(", ")}") unless missing.empty?
          result = @output.with_attributes(@output.attributes.merge(routes: @routes.freeze, routed_outcomes: @outcomes.freeze))
          resolved.map { |node| node.equal?(@output) ? result : node }
        end

        private

        def resolve_exit(node)
          if node.attribute?(:depends_on)
            issue(node, "cannot mix raw and typed exits")
            return node
          end

          route = node.attribute?(:from) ? forward(node) : fixed(node)
          @routes[node.name] = route.freeze
          roots = route.key?(:from) ? [route[:from]] : route.fetch(:guard, []) + node.attributes.fetch(:inputs, {}).values.grep(Symbol)
          node.with_attributes(node.attributes.merge(route: route, depends_on: roots.uniq.freeze))
        end

        def forward(node)
          source = node.attribute(:from)
          keep = node.attribute(:continue_on)
          route = { from: source, continue_on: keep }
          type = @sources[source]
          unless self.class.variant?(type) && type.variants.key?(keep)
            issue(node, "requires a prior variant :#{source} with the declared continuation")
            return route
          end
          issue(node, "already narrowed :#{source}") if @routes.values.any? { |previous| previous[:from] == source }

          type.variants.each do |tag, descriptor|
            next if tag == keep

            if descriptor.fields.empty? && @output.attribute(:port_type).imports?(type, tag)
              register(node, tag)
            else
              issue(node, "case :#{tag} must be imported without payload from #{type.name}")
            end
          end
          route
        end

        def fixed(node)
          outcome = node.attributes.fetch(:outcome, node.name)
          register(node, outcome)
          inputs = node.attributes.fetch(:inputs, {})
          route = { outcome: outcome, inputs: inputs.merge(node.attributes.fetch(:projections, {})).freeze }
          guard = node.attribute(:callable)
          if guard
            issue(node, "guard expects required keywords only") unless guard.parameters.all? { |kind, _| kind == :keyreq }
            route[:guard] = guard.parameters.map(&:last).compact.freeze
          else
            @terminal = node.name
          end
          route
        end

        def register(node, tag)
          descriptor = @cases[tag]
          return issue(node, "unknown outcome #{tag.inspect}") unless descriptor
          return issue(node, "duplicate route for :#{tag}") if @outcomes.key?(tag)

          @outcomes[tag] = { description: descriptor.description, via: node.name }.freeze
        end

        def issue(node, message)
          @findings << FlowControl.issue(node, message)
        end
      end
    end
  end
end
