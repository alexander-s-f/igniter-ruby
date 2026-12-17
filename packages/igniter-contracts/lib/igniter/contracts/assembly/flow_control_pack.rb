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
          kernel.dsl_keywords.register(:finish, DslKeyword.new(:finish) do |name, builder:, depends_on: [], call: nil, &block|
            raise ArgumentError, "finish :#{name} accepts either call: or a block" if call && block

            builder.add_operation(kind: :finish, name: name, depends_on: depends_on, callable: block || call)
          end)
          kernel.validators.register(:flow, Execution::FlowControl.method(:validate))
          kernel.runtime_handlers.register(:finish, Execution::BaselineRuntime.method(:handle_compute))
          kernel.diagnostics_contributors.register(:flow, Execution::FlowControl)
          kernel
        end
      end
    end
  end
end
