# frozen_string_literal: true

module Igniter
  module Contracts
    module Assembly
      module SourcePack
        module_function

        def manifest
          PackManifest.new(name: :source, node_contracts: [PackManifest.node(:fact, requires_dsl: false)],
                           registry_contracts: [PackManifest.dsl_keyword(:source), PackManifest.normalizer(:source_ports)])
        end

        def install_into(kernel)
          kernel.nodes.register(:fact, NodeType.new(kind: :fact, metadata: { category: :data }))
          kernel.dsl_keywords.register(:source, DslKeyword.new(:source, method(:declare)))
          kernel.normalizers.register(:source_ports, Execution::SourcePorts.method(:normalize))
          kernel.runtime_handlers.register(:fact, method(:read))
          kernel
        end

        def declare(name, schema, only:, builder:, &block)
          raise ArgumentError, "source expects only:, not a block" if block
          raise ArgumentError, "expected a Source schema" unless schema.is_a?(Class) && schema < Igniter::Source
          raise ArgumentError, "expected an explicit fact list" unless only.is_a?(Array)

          source = builder.add_operation(kind: :input, name: name, port_type: schema, source: true)
          only.each do |key|
            type = schema.facts.fetch(key) { raise ArgumentError, "unknown fact #{key.inspect} on #{schema.name}" }
            builder.add_operation(kind: :fact, name: key, depends_on: [name], port_type: type)
          end
          source
        end

        def read(operation:, state:, **)
          source = state.fetch(operation.attribute(:depends_on).first)
          source.read(operation.attributes.fetch(:fact_name, operation.name))
        end
      end
    end
  end
end
