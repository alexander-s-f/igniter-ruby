# frozen_string_literal: true

module Igniter
  class Contract
    OutputSelection = Struct.new(:contract, :name)

    class ResultReader
      def initialize(outputs)
        @outputs = outputs
        freeze
      end

      def output(name)
        @outputs.fetch(name.to_sym)
      rescue KeyError
        raise KeyError, "unknown contract output #{name}"
      end

      def to_h
        @outputs.to_h
      end

      def method_missing(name, *args, &block)
        return output(name) if args.empty? && block.nil? && @outputs.key?(name)
        raise KeyError, "unknown contract output #{name}" if args.empty? && block.nil?

        super
      end

      def respond_to_missing?(name, include_private = false)
        @outputs.key?(name) || super
      end
    end

    class << self
      attr_writer :profile

      def inherited(subclass)
        super
        subclass.profile = profile
      end

      def define(&block)
        raise ArgumentError, "contract definition requires a block" unless block

        @definition_block = block
        @compiled_graphs = {}
        self
      end

      def [](output)
        OutputSelection.new(self, output.to_sym).freeze
      end

      def definition_block
        @definition_block || raise(Contracts::Error, "#{name || self} does not define a contract")
      end

      def profile
        @profile || Contracts.default_profile
      end

      def compile(profile: self.profile)
        compiled_graphs.fetch(profile.fingerprint) do
          compiled_graphs[profile.fingerprint] = Contracts.compile(profile: profile, &definition_block)
        end
      end

      def describe(profile: self.profile)
        compile(profile: profile).describe.merge(contract: name).freeze
      end

      def build(inputs = nil, profile: self.profile, **keyword_inputs)
        request = Request.new(self, profile, (inputs || {}).merge(keyword_inputs))
        Types::Admission.new(name, request)
      rescue Types::AdmissionError => e
        Types::Admission.new(name, e.violation)
      end

      def build!(inputs = nil, profile: self.profile, **keyword_inputs)
        build(inputs, profile: profile, **keyword_inputs).value!
      end

      def call(inputs = nil, profile: self.profile, observer: nil, **keyword_inputs)
        new(inputs, profile: profile, observer: observer, **keyword_inputs)
      end

      def execution_report(inputs = nil, profile: self.profile, **keyword_inputs)
        graph = compile(profile: profile)
        Contracts.execution_report(graph, inputs: (inputs || {}).merge(keyword_inputs), profile: profile)
      end

      def execute(inputs = nil, profile: self.profile, observer: nil, **keyword_inputs)
        contract = new(inputs, profile: profile, observer: observer, **keyword_inputs)
        contract.execution_result
      end

      private

      def compiled_graphs
        @compiled_graphs ||= {}
      end
    end

    attr_reader :inputs, :profile, :execution_result

    def initialize(inputs = nil, profile: self.class.profile, observer: nil, **keyword_inputs)
      @profile = profile
      run!(normalize_inputs(inputs, keyword_inputs), observer: observer)
    end

    def result
      ResultReader.new(execution_result.outputs)
    end

    def outputs
      execution_result.outputs
    end

    def explain
      execution_result.explain
    end

    def output(name)
      result.output(name)
    end

    def success?
      true
    end

    def failure?
      !success?
    end

    def update_inputs(inputs = nil, observer: nil, **keyword_inputs)
      run!(@inputs.merge(normalize_inputs(inputs, keyword_inputs)), observer: observer)
      self
    end

    def to_h
      {
        contract: self.class.name,
        inputs: inputs.dup,
        outputs: outputs.to_h,
        success: success?
      }
    end

    private

    def run!(candidate, observer:)
      graph = self.class.compile(profile: profile)
      run = Contracts.execute(graph, inputs: candidate, profile: profile, observer: observer)
      @inputs = graph.typed? ? candidate.keys.to_h { |key| [key, run.state.fetch(key)] }.freeze : candidate
      @execution_result = run
    end

    def normalize_inputs(inputs, keyword_inputs)
      normalized_inputs = {}
      normalized_inputs.merge!(inputs) if inputs
      normalized_inputs.merge!(keyword_inputs)
      normalized_inputs.transform_keys(&:to_sym)
    end
  end
end
