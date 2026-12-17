# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      # Check declarations in execution order. Ruby blocks are opaque producers;
      # only public outputs and direct child bindings promise a type on both ends.
      class TypedPorts
        def self.describe(operations)
          inputs = {}
          nodes = {}
          outputs = {}
          bindings = {}
          operations.each do |node|
            next unless node.attribute?(:port_type)

            type = node.attribute(:port_type).name
            case node.kind
            when :input then inputs[node.name] = type
            when :output then outputs[node.name] = type
            else nodes[node.name] = type
            end
            next unless node.kind == :compose

            sources = node.attribute(:inputs)
            sources = sources.merge(node.attribute(:projections)).freeze if node.attribute?(:projections)
            bindings[node.name] = { output: node.attribute(:output_name), inputs: sources }.freeze
          end
          ports = { inputs: inputs.freeze, nodes: nodes.freeze, outputs: outputs.freeze }.freeze
          { ports: ports, bindings: bindings.freeze }
        end

        def initialize
          @producers = {}
          @outputs = {}
          @findings = []
        end

        def validate(operations)
          operations.each do |node|
            check_order(node) unless node.kind == :compose
            next unless %i[input compute compose output].include?(node.kind)

            type = declaration(node)
            if node.output?
              issue(:duplicate_output, node, "already declared") if @outputs.key?(node.name)
              @outputs[node.name] = type
              connect(node, node.name, node.name, type)
            else
              check_arguments(node) if node.kind == :compute
              check_bindings(node) if node.kind == :compose
              @producers[node.name] = type
            end
          end
          @findings
        end

        private

        def declaration(node)
          return issue(:missing_port_type, node, "requires an explicit type") unless node.attribute?(:port_type)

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
          Array(node.attributes[:depends_on]).each do |name|
            next if @producers.key?(name)

            issue(:forward_reference, node, "requires a preceding typed producer :#{name}")
          end
        end

        def check_arguments(node)
          callable = node.attributes[:callable]
          return unless callable.respond_to?(:call)

          signature = callable.is_a?(Proc) || callable.is_a?(Method) ? callable : callable.method(:call)
          params = signature.parameters
          keys = Array(node.attributes[:depends_on]).dup
          keys << :evidence if node.attribute?(:rejects)
          required = params.filter_map { |kind, key| key if kind == :keyreq }
          accepted = params.filter_map { |kind, key| key if %i[keyreq key].include?(kind) }
          extra = keys - accepted
          positional = params.assoc(:req) || params.assoc(:opt)
          return if (required - keys).empty? && (extra.empty? || params.assoc(:keyrest)) && !positional

          issue(:port_argument_mismatch, node, "dependencies must match callable keywords")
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

        def connect(node, source, target, expected, path: nil)
          return issue(:forward_reference, node, "requires a preceding typed producer :#{source}") unless @producers.key?(source)

          actual = @producers.fetch(source)
          return unless actual && expected

          if path
            actual = projected_type(node, path, actual, target, expected)
            return unless actual
          end
          return if actual == expected

          label = path ? path.join(".") : source
          issue(:port_type_mismatch, node, "#{label}: #{actual.name} -> #{target}: #{expected.name}",
                source: path || source, target: target, actual: actual.name, expected: expected.name)
        end

        def projected_type(node, path, type, target, expected)
          path.drop(1).each do |field|
            unless type.is_a?(Class) && type < Igniter::Record && type.fields.key?(field)
              return issue(:invalid_port_projection, node,
                           "#{path.join(".")} -> #{target}: #{expected.name}; #{type.name} has no declared record field :#{field}",
                           source: path, target: target, field: field, actual: type.name, expected: expected.name)
            end
            type = type.fields.fetch(field)
          end
          type
        end

        def issue(code, node, detail, **metadata)
          @findings << ValidationFinding.new(code: code, message: "#{node.kind} :#{node.name} #{detail}",
                                             subjects: [node.name], metadata: metadata)
          nil
        end
      end
    end
  end
end
