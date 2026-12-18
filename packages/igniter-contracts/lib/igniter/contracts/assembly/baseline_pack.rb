# frozen_string_literal: true

module Igniter
  module Contracts
    module Assembly
      module BaselinePack
        module_function

        def manifest
          PackManifest.new(
            name: :baseline,
            node_contracts: BASELINE_NODE_KINDS.keys.map { |kind| PackManifest.node(kind) },
            registry_contracts: [
              PackManifest.dsl_keyword(:purpose),
              PackManifest.dsl_keyword(:rule),
              PackManifest.normalizer(:normalize_operation_attributes),
              PackManifest.validator(:uniqueness),
              PackManifest.validator(:outputs),
              PackManifest.validator(:dependencies),
              PackManifest.validator(:dependency_cycles),
              PackManifest.validator(:callables),
              PackManifest.validator(:effect_dependencies),
              PackManifest.validator(:effect_payload_builders),
              PackManifest.validator(:effect_adapters),
              PackManifest.validator(:types),
              PackManifest.executor(:inline),
              PackManifest.diagnostic(:baseline_summary)
            ]
          )
        end

        BASELINE_NODE_KINDS = {
          input: NodeType.new(kind: :input, metadata: { category: :data }),
          const: NodeType.new(kind: :const, metadata: { category: :value }),
          compute: NodeType.new(kind: :compute, metadata: { category: :data }),
          effect: NodeType.new(kind: :effect, metadata: { category: :effect }),
          output: NodeType.new(kind: :output, metadata: { category: :terminal })
        }.freeze

        OMITTED = Object.new.freeze

        BASELINE_DSL_KEYWORDS = {
          purpose: DslKeyword.new(:purpose, lambda { |text, builder:|
            builder.semantics.purpose(text)
          }),
          rule: DslKeyword.new(:rule, lambda { |node, text, builder:, observe: nil|
            builder.semantics.rule(node, text, observe: observe)
          }),
          input: DslKeyword.new(:input, lambda { |name, type = OMITTED, builder:, **attributes|
            attributes[:port_type] = type unless type.equal?(OMITTED)
            builder.add_operation(kind: :input, name: name, **attributes)
          }),
          const: DslKeyword.new(:const, lambda { |name, value, builder:|
            builder.add_operation(kind: :const, name: name, value: value)
          }),
          compute: DslKeyword.new(:compute, lambda { |name, child = OMITTED, builder:, **attributes, &block|
            unless child.equal?(OMITTED)
              raise ArgumentError, "child compute does not take a block" if block

              selection = child.is_a?(Contract::OutputSelection) ? child : Contract::OutputSelection.new(child, nil)
              raise ArgumentError, "expected a child contract or output selector" unless selection.contract.is_a?(Class) && selection.contract < Contract

              next builder.compose(name, contract: selection.contract, inputs: attributes, output: selection.name, typed: true)
            end

            raise ArgumentError, "compute :#{name} accepts either call: or a block" if block && attributes.key?(:call)
            raise ArgumentError, "compute :#{name} projections are derived from inputs:" if attributes.key?(:projections)

            normalized_attributes = attributes.dup
            if attributes.key?(:inputs)
              typed = attributes.key?(:returns) && (block || attributes.key?(:call)) && !attributes.key?(:using)
              raise ArgumentError, "compute :#{name} inputs: requires returns: and a block or call:" unless typed
              raise ArgumentError, "compute :#{name} cannot combine inputs: and depends_on:" if attributes.key?(:depends_on)

              normalized_attributes.merge!(builder.callable_bindings(name, attributes.fetch(:inputs)))
            end
            normalized_attributes[:callable] = normalized_attributes.delete(:call) if normalized_attributes.key?(:call)
            if normalized_attributes.key?(:using)
              raise ArgumentError, "rejects: requires a compute block or call:" if normalized_attributes.key?(:rejects)

              target = normalized_attributes.delete(:using)
              output_name = normalized_attributes.delete(:output)&.to_sym
              normalized_attributes[:callable] = lambda do |**values|
                payload = Contractable.invoke(target, **values).to_h
                output_name && payload.fetch(:success) ? payload.fetch(:outputs).fetch(output_name) : payload
              end
            end
            normalized_attributes[:callable] = block if block
            if normalized_attributes.key?(:returns)
              normalized_attributes[:port_type] = normalized_attributes.delete(:returns)
              if !normalized_attributes.key?(:depends_on) && (block || attributes.key?(:call))
                normalized_attributes[:depends_on] = builder.infer_dependencies(
                  name, normalized_attributes[:callable], evidence: attributes.key?(:rejects)
                )
              end
            end
            builder.add_operation(kind: :compute, name: name, **normalized_attributes)
          }),
          effect: DslKeyword.new(:effect, lambda { |name, using:, builder:, callable: nil, **attributes, &block|
            normalized_attributes = attributes.dup
            normalized_attributes[:using] = using.to_sym
            normalized_attributes[:callable] = block if block
            normalized_attributes[:callable] = callable if callable && !block
            builder.add_operation(kind: :effect, name: name, **normalized_attributes)
          }),
          output: DslKeyword.new(:output, lambda { |name, type = OMITTED, builder:, **attributes, &block|
            attributes[:port_type] = type unless type.equal?(OMITTED)
            builder.semantics.outcomes(name, &block) if block
            builder.add_operation(kind: :output, name: name, **attributes)
          })
        }.freeze

        BASELINE_DIAGNOSTICS = {
          baseline_summary: Module.new do
            module_function

            def augment(report:, result:, profile:) # rubocop:disable Lint/UnusedMethodArgument
              report.add_section(:baseline_summary, {
                                   outputs: result.outputs.keys.sort,
                                   state: result.state.keys.sort
                                 })
            end
          end
        }.freeze

        def install_into(kernel)
          install_nodes(kernel)
          install_dsl_keywords(kernel)
          install_normalizers(kernel)
          install_validators(kernel)
          install_runtime_handlers(kernel)
          install_executors(kernel)
          install_diagnostics(kernel)
          kernel
        end

        def install_nodes(kernel)
          BASELINE_NODE_KINDS.each do |key, value|
            kernel.nodes.register(key, value)
          end
        end

        def install_dsl_keywords(kernel)
          BASELINE_DSL_KEYWORDS.each do |key, value|
            kernel.dsl_keywords.register(key, value)
          end
        end

        def install_normalizers(kernel)
          kernel.normalizers.register(:normalize_operation_attributes, Execution::BaselineNormalizers.method(:normalize_operation_attributes))
        end

        def install_validators(kernel)
          kernel.validators.register(:uniqueness, Execution::BaselineValidators.method(:validate_uniqueness))
          kernel.validators.register(:outputs, Execution::BaselineValidators.method(:validate_outputs))
          kernel.validators.register(:dependencies, Execution::BaselineValidators.method(:validate_dependencies))
          kernel.validators.register(:dependency_cycles, Execution::BaselineValidators.method(:validate_dependency_cycles))
          kernel.validators.register(:callables, Execution::BaselineValidators.method(:validate_callables))
          kernel.validators.register(:effect_dependencies, Execution::BaselineValidators.method(:validate_effect_dependencies))
          kernel.validators.register(:effect_payload_builders, Execution::BaselineValidators.method(:validate_effect_payload_builders))
          kernel.validators.register(:effect_adapters, Execution::BaselineValidators.method(:validate_effect_adapters))
          kernel.validators.register(:types, Execution::BaselineValidators.method(:validate_types))
        end

        def install_runtime_handlers(kernel)
          kernel.runtime_handlers.register(:input, Execution::BaselineRuntime.method(:handle_input))
          kernel.runtime_handlers.register(:const, Execution::ConstRuntime.method(:handle_const))
          kernel.runtime_handlers.register(:compute, Execution::BaselineRuntime.method(:handle_compute))
          kernel.runtime_handlers.register(:effect, Execution::BaselineRuntime.method(:handle_effect))
          kernel.runtime_handlers.register(:output, Execution::BaselineRuntime.method(:handle_output))
        end

        def install_executors(kernel)
          kernel.executors.register(:inline, Execution::InlineExecutor.method(:call))
        end

        def install_diagnostics(kernel)
          BASELINE_DIAGNOSTICS.each do |key, value|
            kernel.diagnostics_contributors.register(key, value)
          end
        end
      end
    end
  end
end
