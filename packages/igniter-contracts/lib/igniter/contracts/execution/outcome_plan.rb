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

        # Bindings keep producer names even when the public route shows field paths.
        def self.roots(node, route)
          check = route.key?(:from) ? [route.fetch(:from)] : route.fetch(:guard, [])
          payload = node.attributes.fetch(:inputs, {}).values.grep(Symbol)
          [check, payload]
        end

        def initialize(output, findings)
          @output = output
          @cases = output.attribute(:port_type).variants
          @findings = findings
          @sources = {}
          @routes = {}
          @remaining = {}
          @finishes_by_case = {}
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

          @remaining.each do |source, (exit_node, remaining)|
            next if remaining.one?

            detail = remaining.empty? ? "none" : remaining.join(", ")
            issue(exit_node, "exits on :#{source} must leave exactly one case; remaining: #{detail}")
          end
          issue(@output, "requires an unconditional terminal finish") unless @terminal
          missing = @cases.keys - @finishes_by_case.keys
          issue(@output, "unrouted cases: #{missing.join(", ")}") unless missing.empty?
          result = @output.with_attributes(@output.attributes.merge(routes: @routes.freeze, routed_outcomes: routed_outcomes))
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
          check, payload = self.class.roots(node, route)
          node.with_attributes(node.attributes.merge(route: route, depends_on: (check | payload).freeze))
        end

        def forward(node)
          source = node.attribute(:from)
          route = { from: source }
          type = @sources[source]
          unless self.class.variant?(type)
            issue(node, "requires a prior variant :#{source}")
            return route
          end

          tags = node.attributes[:cases]
          if node.attribute?(:group)
            route[:group] = node.attribute(:group)
            tags = type.groups[route[:group]]
          end
          unless tags
            issue(node, "unknown group :#{route[:group]} on :#{source}; use .is for a single case")
            return route
          end
          previous, available = @remaining[source]
          available ||= type.variants.keys
          if previous && available.one?
            issue(node, "already narrowed :#{source} to :#{available.first}")
            return route
          end

          tags.each { |tag| forward_case(node, type, tag, available) }
          remaining = (available - tags).freeze
          @remaining[source] = [node, remaining]
          route.merge(cases: tags, remaining: remaining)
        end

        def forward_case(node, type, tag, available)
          descriptor = type.variants[tag]
          return issue(node, "unknown case :#{tag} on :#{node.attribute(:from)}; use .in for a group") unless descriptor
          return issue(node, "case :#{tag} already forwarded") unless available.include?(tag)

          imported = descriptor.fields.empty? && @output.attribute(:port_type).imports?(type, tag)
          return issue(node, "case :#{tag} must be imported without payload from #{type.name}") unless imported

          register(node, tag)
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
          return issue(node, "unknown outcome #{tag.inspect}") unless @cases.key?(tag)

          (@finishes_by_case[tag] ||= []) << node.name
        end

        # Group only the description. Execution priority belongs to the finishes.
        def routed_outcomes
          @finishes_by_case.to_h do |tag, names|
            via = names.one? ? names.first : names.freeze
            [tag, { description: @cases.fetch(tag).description, via: via }.freeze]
          end.freeze
        end

        def issue(node, message)
          @findings << FlowControl.issue(node, message)
        end
      end
    end
  end
end
