# frozen_string_literal: true

module Igniter
  module Contracts
    module Execution
      class Builder
        def self.build(profile:, &block)
          builder = new(profile: profile)
          builder.instance_eval(&block)
          builder
        end

        attr_reader :profile, :operations, :findings

        def initialize(profile:)
          @profile = profile
          @operations = []
          @findings = []
          @scope = Object.new.freeze
        end

        def port(name)
          raise ArgumentError, "port expects a symbol" unless name.is_a?(Symbol)

          PortReference.new(@scope, [name])
        end

        def infer_dependencies(name, callable, evidence:)
          return [] unless callable.respond_to?(:call) # The callable validator reports a missing implementation.

          signature = CallableSignature.new(callable)
          injected = evidence ? [:evidence] : []
          ambiguous = signature.ambiguous - injected
          unless ambiguous.empty?
            findings << ValidationFinding.new(
              code: :explicit_dependencies_required, subjects: [name],
              message: "compute :#{name} requires explicit depends_on: or inputs: for optional or variadic parameters: #{ambiguous.join(", ")}",
              metadata: { ambiguous: ambiguous.freeze }
            )
          end
          signature.required - injected
        end

        def callable_bindings(name, inputs)
          raise ArgumentError, "compute :#{name} inputs: expects a keyword-to-port map" unless inputs.is_a?(Hash) && inputs.keys.all?(Symbol)

          roots, paths = resolve_bindings(name, inputs.dup.freeze, typed: true, kind: :compute)
          bindings = { inputs: roots, depends_on: roots.values.grep(Symbol).uniq }
          bindings[:projections] = paths unless paths.empty?
          bindings
        end

        # Only finish interprets these paths as selectors. Ordinary record
        # projections can still have fields named :is or :in.
        def finish_binding(name, condition)
          inline = condition.is_a?(PortReference::CaseSet)
          port = inline ? condition.port : condition
          roots, paths = resolve_bindings(name, { from: port }, typed: true, kind: :finish)
          case [inline, paths[:from]]
          in [true, nil] then { from: roots.fetch(:from), cases: condition.tags }
          in [false, [source, :is, tag]] then { from: source, cases: [tag].freeze }
          in [false, [source, :in, group]] then { from: source, group: group }
          else
            raise ArgumentError, "finish :#{name} expects port.is.case, port.in.group or port.in(:a, :b)"
          end
        end

        def resolve_bindings(node, inputs, typed:, kind: :compose)
          return [inputs, {}] unless inputs.any? { |_target, source| source.is_a?(PortReference) }

          projections = {}
          roots = inputs.to_h do |target, source|
            next [target, source] unless source.is_a?(PortReference)

            unless typed && source.belongs_to?(@scope)
              code = typed ? :foreign_port_reference : :untyped_port_reference
              reason = typed ? "belongs to another graph" : "requires a typed child"
              findings << ValidationFinding.new(
                code: code, subjects: [node],
                message: "#{kind} :#{node} input :#{target}: #{source.path.join(".")} #{reason}",
                metadata: { source: source.path, target: target }
              )
            end
            projections[target] = source.path if source.path.length > 1
            [target, source.path.first]
          end
          [roots.freeze, projections.freeze]
        end

        def semantics
          @semantics ||= Semantics.new
        end

        def declared_semantics
          @semantics
        end

        def declare_output(name, **attributes, &block)
          OutputScope.new(self, name).declare(&block) if block
          add_operation(kind: :output, name: name, **attributes)
        end

        def add_operation(kind:, name:, **attributes)
          normalized_kind = kind.to_sym
          raise ArgumentError, "source_paths is reserved for the compiler" if attributes.key?(:source_paths)

          unless profile.supports_node_kind?(normalized_kind)
            raise UnknownNodeKindError,
                  "unknown node kind #{normalized_kind}"
          end

          node = Operation.new(kind: normalized_kind, name: name, attributes: attributes)
          if (node.output? && (node.attribute?(:routes) || node.attribute?(:routed_outcomes))) ||
             (normalized_kind == :finish && node.attribute?(:route))
            raise ArgumentError, "outcome routing is reserved for the compiler"
          end

          operations << node
          return port(name.to_sym) if attributes.key?(:port_type) && %i[input compute compose].include?(normalized_kind)

          operations
        end

        def method_missing(name, *args, **kwargs, &block)
          raise ArgumentError, "builder: is reserved by the contract DSL" if kwargs.key?(:builder)

          keyword = profile.dsl_keyword(name) { raise UnknownDslKeywordError, "unknown DSL keyword #{name}" }
          keyword.call(*args, builder: self, **kwargs, &block)
        end

        def respond_to_missing?(name, include_private = false)
          profile.dsl_keywords.key?(name.to_sym) || super
        end
      end
    end
  end
end
