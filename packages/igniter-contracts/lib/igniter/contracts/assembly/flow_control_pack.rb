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

        def declare(name, builder:, **options, &block)
          if options.key?(:depends_on) || options.key?(:call)
            raise ArgumentError, "finish :#{name} cannot mix raw and typed options" unless (options.keys - %i[depends_on call]).empty?
            raise ArgumentError, "finish :#{name} accepts either call: or a block" if options[:call] && block

            return builder.add_operation(kind: :finish, name: name, depends_on: options.fetch(:depends_on, []),
                                         callable: block || options[:call])
          end
          # The output declaration disambiguates a bare guard/terminal from a legacy finish.
          return builder.add_operation(kind: :finish, name: name, callable: block) if options.empty?

          if options.key?(:from) || options.key?(:continue_on)
            raise ArgumentError, "finish :#{name} expects only from: and continue_on:" unless options.keys.sort == %i[continue_on from] && !block

            roots, paths = builder.resolve_bindings(name, { from: options[:from] }, typed: true, kind: :finish)
            source = roots.fetch(:from)
            raise ArgumentError, "finish :#{name} expects a whole variant port" unless source.is_a?(Symbol) && paths.empty?

            return builder.add_operation(kind: :finish, name: name, from: source, continue_on: options[:continue_on])
          end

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
