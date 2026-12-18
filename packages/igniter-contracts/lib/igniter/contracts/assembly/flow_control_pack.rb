# frozen_string_literal: true

module Igniter
  module Contracts
    module Assembly
      module FlowControlPack
        module_function

        def manifest
          PackManifest.new(
            name: :flow_control,
            node_contracts: [PackManifest.node(:finish)],
            registry_contracts: [PackManifest.validator(:flow), PackManifest.diagnostic(:flow)]
          )
        end

        def install_into(kernel)
          kernel.nodes.register(:finish, NodeType.new(kind: :finish, metadata: { category: :control }))
          kernel.dsl_keywords.register(:finish, DslKeyword.new(:finish, method(:declare)))
          kernel.validators.register(:flow, Execution::FlowControl.method(:validate))
          kernel.runtime_handlers.register(:finish, Execution::FlowControl.method(:handle_finish))
          kernel.diagnostics_contributors.register(:flow, Execution::FlowControl)
          kernel
        end

        def declare(name, *conditions, builder:, **options, &block)
          unless conditions.empty?
            raise ArgumentError, "finish :#{name} expects one selector without options or a block" unless conditions.size == 1 && options.empty? && !block

            return builder.add_operation(kind: :finish, name: name, **builder.finish_binding(name, conditions.first))
          end

          if options.key?(:depends_on) || options.key?(:call)
            raise ArgumentError, "finish :#{name} cannot mix raw and typed options" unless (options.keys - %i[depends_on call]).empty?
            raise ArgumentError, "finish :#{name} accepts either call: or a block" if options[:call] && block

            return builder.add_operation(kind: :finish, name: name, depends_on: options.fetch(:depends_on, []),
                                         callable: block || options[:call])
          end
          # The output declaration disambiguates a bare guard/terminal from a legacy finish.
          return builder.add_operation(kind: :finish, name: name, callable: block) if options.empty?

          raise ArgumentError, "unknown finish options" unless (options.keys - %i[outcome inputs]).empty?

          inputs = options.fetch(:inputs, {})
          inputs = inputs.to_h { |key| [key, key] } if inputs.is_a?(Array) && inputs.all?(Symbol) && inputs.uniq == inputs
          raise ArgumentError, "finish inputs must be a field map or unique symbols" unless inputs.is_a?(Hash) && inputs.keys.all?(Symbol)

          roots, paths = builder.resolve_bindings(name, inputs.dup.freeze, typed: true, kind: :finish)
          builder.add_operation(kind: :finish, name: name, outcome: options.fetch(:outcome, name.to_sym),
                                callable: block, inputs: roots, projections: paths.freeze)
        end
      end
    end
  end
end
