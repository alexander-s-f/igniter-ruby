# frozen_string_literal: true

module Igniter
  module Contracts
    class Environment
      attr_reader :profile

      def initialize(profile:)
        @profile = profile
        @adapters = {}.freeze
      end

      def compile(&block)
        Contracts.compile(profile: profile, &block)
      end

      def validation_report(&block)
        Contracts.validation_report(profile: profile, &block)
      end

      def compilation_report(&block)
        Contracts.compilation_report(profile: profile, &block)
      end

      def execution_report(compiled_graph, inputs:)
        Contracts.execution_report(compiled_graph, inputs: inputs, profile: profile)
      end

      OMITTED = Object.new.freeze
      private_constant :OMITTED

      def execute(target, inputs: OMITTED, observer: nil)
        if target.instance_of?(Contract::Request)
          raise ArgumentError, "a built request already owns its inputs" unless inputs.equal?(OMITTED)

          return Contracts.execute(target.graph, inputs: target, profile: target.profile, observer: observer)
        end

        raise ArgumentError, "expected a contract request or compiled graph" unless target.is_a?(CompiledGraph)
        raise ArgumentError, "missing keyword: :inputs" if inputs.equal?(OMITTED)

        Contracts.execute(target, inputs: inputs, profile: profile, observer: observer)
      end

      def execute_with(executor_name, compiled_graph, inputs:, runtime: Execution::Runtime, observer: nil)
        Contracts.execute_with(
          executor_name,
          compiled_graph,
          inputs: inputs,
          profile: profile,
          runtime: runtime,
          observer: observer
        )
      end

      def run(inputs:, observer: nil, &block)
        execute(compile(&block), inputs: inputs, observer: observer)
      end

      def diagnose(result)
        Contracts.diagnose(result, profile: result.request_profile || profile)
      end

      def bind(effect, adapter)
        raise ArgumentError, "expected an effect definition" unless effect.is_a?(Class) && effect < Effect

        callable = adapter.respond_to?(:call) && Execution::CallableSignature.new(adapter)
        raise ArgumentError, "adapter must accept call(command:)" unless callable && callable.mismatches([:command]).empty?

        type = effect.command_type
        raise DuplicateRegistrationError, "already bound #{effect.name}" if @adapters.key?(type)

        @adapters = @adapters.merge(type => adapter).freeze
        self
      end

      def perform(command)
        raise ArgumentError, "expected an admitted effect command" unless command.is_a?(Effect::CommandValue)

        type = command.class
        adapter = @adapters.fetch(type) { raise UnknownEffectError, "unbound command #{type.name}" }
        raise ArgumentError, "invalid command" unless type.admit(command, []).equal?(command)

        dispatch(type.effect, adapter, command)
      end

      def apply_effect(effect_name, payload:, context: {})
        Contracts.apply_effect(effect_name, payload: payload, context: context, profile: profile)
      end

      private

      # Once the adapter is entered a missing or malformed acknowledgment
      # cannot prove rollback. Preserve uncertainty and never retry here.
      def dispatch(effect, adapter, command)
        phase = :adapter
        candidate = adapter.call(command: command)
        phase = :receipt
        receipt = effect.receipt_type.check(candidate).value!
        Execution::EffectResult.new(effect, receipt: receipt)
      rescue StandardError => e
        failure = { phase: phase, error_class: e.class.name }.freeze
        Execution::EffectResult.new(effect, failure: failure)
      end
    end
  end
end
