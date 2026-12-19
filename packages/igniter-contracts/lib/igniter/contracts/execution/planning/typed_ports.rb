# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Check declarations in execution order. Ruby blocks are opaque producers;
      # only public outputs and direct child bindings promise a type on both ends.
      class TypedPorts
        # Only a projection of the root variant can be proved by a later selector.
        class UnprovenProjection < ValidationFinding; end

        def self.describe(operations, catalog)
          inputs = {}
          nodes = {}
          outputs = {}
          bindings = {}
          operations.each do |node|
            next unless node.attribute?(:port_type)

            type = catalog.reference(node.attribute(:port_type))
            case node.kind
            when :input then inputs[node.name] = type
            when :output then outputs[node.name] = type
            else nodes[node.name] = type
            end
            sources = node.input_bindings
            next unless sources

            binding = { inputs: sources }
            binding[:output] = node.attribute(:output_name) if node.kind == :compose
            bindings[node.name] = binding.freeze
          end
          ports = { inputs: inputs.freeze, nodes: nodes.freeze, outputs: outputs.freeze }.freeze
          { ports: ports, bindings: bindings.freeze }
        end

        def initialize
          @producers = {}
          @remaining = {}
          @outputs = {}
          @findings = []
        end

        def validate(operations)
          routed = operations.find { |node| node.output? && node.attribute?(:routed_outcomes) }
          validate_sources(operations, routed) if operations.any?(&:source?)
          operations.each do |node|
            check_order(node) unless node.kind == :compose
            check_exit(node, routed.attribute(:port_type)) if routed && node.kind == :finish && node.attribute?(:route)
            next unless %i[input fact compute compose output].include?(node.kind)

            type = declaration(node)
            if node.output?
              issue(:duplicate_output, node, "already declared") if @outputs.key?(node.name)
              @outputs[node.name] = type
              connect(node, node.name, node.name, type) unless node.equal?(routed)
            else
              check_arguments(node) if node.kind == :compute
              check_bindings(node) if node.kind == :compose
              @producers[node.name] = type
            end
          end
          @findings
        end

        private

        # Neither facts nor reader consumers may fall back to linear execution.
        # Passing a port to a guard never authorizes it in that finish's payload.
        def validate_sources(operations, routed)
          sources = operations.select(&:source?).map(&:name)
          readers = SourcePorts.readers(operations)
          consumer = operations.find { |node| node.kind == :fact || readers.key?(node.name) }
          unplanned = consumer && !(routed && ExecutionPlan.supported?(operations))
          issue(:unplanned_fact, consumer, "requires a plannable typed finish graph") if unplanned

          operations.each do |node|
            next if %i[fact compose].include?(node.kind)

            direct = SourcePorts.direct_dependencies(node)
            allowed = readers.fetch(node.name, [])
            if node.kind == :finish && node.binds_inputs?
              # Only the guard can take a reader; payload fields must be values.
              guard = node.attributes.dig(:route, :guard) || []
              direct |= guard - allowed
            else
              direct -= allowed
            end
            next unless direct.intersect?(sources)

            issue(:opaque_source, node, "depend on an imported fact, not the source binding")
          end
        end

        def declaration(node)
          return issue(:missing_port_type, node, "requires an explicit type") unless node.attribute?(:port_type)
          return node.attribute(:port_type) if node.source?

          if node.kind == :compose && !node.attributes[:port_type]
            # ComposePack reports unknown or ambiguous selections itself.
            return if node.attribute(:compiled_graph).typed? || !node.attribute(:output_name)

            return issue(:missing_port_type, node, "child output :#{node.attribute(:output_name)} is untyped")
          end

          Types.validate!(node.attribute(:port_type))
        rescue Types::DefinitionError => e
          issue(:invalid_port_type, node, e.message)
        end

        def check_order(node)
          if node.kind == :compute && node.attribute?(:inputs)
            # A Ruby signature declares keywords, not destination types.
            return node.attribute(:inputs).each do |key, source|
              connect(node, source, key, path: node.attributes.dig(:projections, key))
            end
          end

          Array(node.attributes[:depends_on]).each do |name|
            next if @producers.key?(name)

            issue(:forward_reference, node, "requires a preceding typed producer :#{name}")
          end
        end

        def check_arguments(node)
          callable = node.attributes[:callable]
          return unless callable.respond_to?(:call)

          keys = node.attribute?(:inputs) ? node.attribute(:inputs).keys : Array(node.attributes[:depends_on]).dup
          keys << :evidence if node.attribute?(:rejects)
          errors = CallableSignature.new(callable).mismatches(keys)
          return if errors.empty?

          details = errors.map { |kind, names| "#{kind}: #{names.join(", ")}" }.join("; ")
          issue(:port_argument_mismatch, node, "dependencies must match callable keywords (#{details})", **errors)
        end

        def check_bindings(node)
          child = node.attribute(:compiled_graph)
          inputs = node.attribute(:inputs)
          child.operations.each do |target|
            next unless target.kind == :input && inputs.key?(target.name)

            source = inputs.fetch(target.name)
            unless source.is_a?(Symbol)
              issue(:invalid_port_binding, node, "input :#{target.name} requires a source port symbol")
              next
            end
            path = node.attributes.dig(:projections, target.name)
            connect(node, source, target.name, target.attributes[:port_type], path: path)
          end
        end

        def check_exit(node, result)
          route = node.attribute(:route)
          if route.key?(:from)
            @remaining[route.fetch(:from)] = route[:remaining]
            return
          end

          descriptor = result.variants[route[:outcome]]
          return unless descriptor

          fields = descriptor.fields
          inputs = node.attributes.fetch(:inputs, {})
          missing = fields.keys - inputs.keys
          extra = inputs.keys - fields.keys
          issue(:outcome_payload_mismatch, node, "missing fields: #{missing.join(", ")}") unless missing.empty?
          issue(:outcome_payload_mismatch, node, "unexpected fields: #{extra.join(", ")}") unless extra.empty?
          fields.each do |key, expected|
            next unless inputs.key?(key)

            source = inputs.fetch(key)
            connect(node, source, key, expected, path: node.attributes.dig(:projections, key))
          end
        end

        def connect(node, source, target, expected = nil, path: nil)
          return issue(:invalid_port_binding, node, "input :#{target} requires a source port symbol") unless source.is_a?(Symbol)
          return issue(:forward_reference, node, "requires a preceding typed producer :#{source}") unless @producers.key?(source)

          actual = @producers.fetch(source)
          actual = projected_type(node, path, actual, target, expected) if actual && path
          return unless actual && expected
          return if compatible?(actual, expected, finish: node.kind == :finish)

          label = path ? path.join(".") : source
          issue(:port_type_mismatch, node, "#{label}: #{actual.name} -> #{target}: #{expected.name}",
                source: path || source, target: target, actual: actual.name, expected: expected.name)
        end

        def compatible?(actual, expected, finish:)
          return true if actual == expected

          # A producer can forget its collection guarantee, never infer the consumer's.
          if actual.is_a?(Class) && (actual < Igniter::Collection || actual < Igniter::Dictionary)
            actual = actual.base_type
            return true if actual == expected
          end

          # The sole checked narrowing is performed by PortAdmission on the selected exit.
          finish && actual.is_a?(Types::Applied) && actual.kind == :List &&
            expected.is_a?(Types::Applied) && expected.kind == :NonEmptyList && actual.element == expected.element
        end

        def projected_type(node, path, type, target, expected)
          path.drop(1).each_with_index do |field, index|
            if index.zero? && type.is_a?(Class) && type < Igniter::Source
              if type.fields.key?(field)
                type = type.fields.fetch(field)
                next
              end
              return issue(:invalid_port_projection, node, "#{path.join(".")}: unknown or unavailable source field or fact :#{field}",
                           source: path, target: target, field: field, actual: type.name, expected: expected&.name)
            end
            fields = if type.is_a?(Class) && type < Igniter::Record
                       type.fields
                     elsif index.zero? && OutcomePlan.variant?(type)
                       remaining = @remaining[path.first]
                       type.variants.fetch(remaining.first).fields if remaining&.one?
                     end
            return unproven(node, path, target, field, type, expected, root: index.zero?) if OutcomePlan.variant?(type) && !fields

            unless fields&.key?(field)
              destination = expected ? "#{target}: #{expected.name}" : target
              return issue(:invalid_port_projection, node,
                           "#{path.join(".")} -> #{destination}; #{type.name} has no declared record field :#{field}",
                           source: path, target: target, field: field, actual: type.name, expected: expected&.name)
            end
            type = fields.fetch(field)
          end
          type
        end

        def unproven(node, path, target, field, type, expected, root:)
          source = path.first
          detail = "#{path.join(".")} -> #{target} requires a preceding finish on #{source}.is.<case> or #{source}.in.<group> leaving one case"
          metadata = { source: path, target: target, field: field, actual: type.name, expected: expected&.name }
          metadata[:remaining] = @remaining[source] || type.variants.keys.freeze if root
          finding = root ? UnprovenProjection : ValidationFinding
          issue(:invalid_port_projection, node, detail, finding: finding, **metadata)
        end

        def issue(code, node, detail, finding: ValidationFinding, **metadata)
          if metadata.key?(:source) && node.attribute?(:source_paths)
            paths = node.attribute(:source_paths)
            metadata[:source] = paths.fetch(metadata[:target], metadata[:source])
          end
          @findings << finding.new(code: code, message: "#{node.kind} :#{node.name} #{detail}",
                                   subjects: [node.name], metadata: metadata)
          nil
        end
      end
    end
  end
end
