# frozen_string_literal: true

require_relative "../../../spec_helper"

module PricingPorts
  class Cents < Igniter::Scalar
    base Integer
  end

  class Minutes < Igniter::Scalar
    base Integer
  end

  class Pricing < Igniter::Contract
    define do
      input :fee, Cents
      compute(:price, returns: Cents) { |fee:| fee * 2 }
      output :price, Cents
    end
  end

  RSpec.describe "Whole-port contract composition" do
    let(:env) { Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack) }

    it "resolves both forms identically, forwards admitted values, and explains without replay" do
      checks = []
      calls = []
      amount = Class.new(Igniter::Scalar) do
        base Integer
        must(:valid) do |value|
          checks << value
          value >= 0
        end
      end
      pricing = Class.new(Igniter::Contract) do
        define do
          input :fee, amount
          compute :price, returns: amount do |fee:|
            calls << fee
            fee * 2
          end
          output :price, amount
        end
      end

      graphs = [pricing, pricing[:price]].map do |source|
        env.compile do
          input :base, amount
          compute :quote, source, fee: :base
          output :quote, amount
        end
      end
      expect(graphs.map(&:describe).uniq.size).to eq(1)
      expect(graphs.first.describe.dig(:bindings, :quote)).to eq(output: :price, inputs: { fee: :base })
      expect(checks).to be_empty
      graphs.each do |graph|
        run = env.execute(graph, inputs: { base: 3 })
        expect(run.output(:quote)).to eq(6)
        2.times { expect(run.explain.fetch(:steps).fetch(0).dig(:child, :steps).size).to eq(1) }
      end
      expect(calls).to eq([3, 3])
      expect(checks).to eq([3, 6, 3, 6])
      expect { env.execute(pricing.compile(profile: env.profile), inputs: { fee: -1 }) }
        .to raise_error(Igniter::Types::AdmissionError)
    end

    it "rejects mismatched port identities and describes both ends" do
      report = env.validation_report do
        input :duration, Minutes
        compute :quote, Pricing, fee: :duration
        output :quote, Cents
      end
      finding = report.findings.find { |item| item.code == :port_type_mismatch }
      expect(finding.metadata).to include(source: :duration, target: :fee, expected: Cents.name, actual: Minutes.name)
      expect(finding.message).to include("duration", "quote", "fee")
    end

    it "compares applied types recursively, including a binding made through compose" do
      list = Class.new(Igniter::Contract) do
        define do
          input :fees, Igniter::List[Cents]
          output :fees, Igniter::List[Cents]
        end
      end
      expect do
        env.compile do
          input :fees, Igniter::List[Minutes]
          compose :quote, contract: list, inputs: [:fees], output: :fees
          output :quote, Igniter::List[Cents]
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /List.*Minutes.*List.*Cents/)

      run = env.run(inputs: { amounts: [0, 1] }) do
        input :amounts, Igniter::List[Cents]
        compute :quote, list, fees: :amounts
        output :quote, Igniter::List[Cents]
      end
      expect(run.output(:quote)).to equal(run.state.fetch(:amounts))
      expect(run.output(:quote)).to be_frozen
    end

    it "requires explicit selection for multiple outputs and rejects unknown ones" do
      child = Class.new(Igniter::Contract) do
        define do
          input :fee, Cents
          input :tax, Cents
          output :fee, Cents
          output :tax, Cents
        end
      end
      compile = lambda do |source|
        env.compile do
          input :amount, Cents
          compute :quote, source, fee: :amount, tax: :amount
          output :quote, Cents
        end
      end
      expect { compile.call(child) }.to raise_error(Igniter::Contracts::ValidationError, /quote.*fee.*tax/)
      expect { compile.call(child[:absent]) }.to raise_error(Igniter::Contracts::ValidationError, /quote/)
      expect(env.execute(compile.call(child[:tax]), inputs: { amount: 7 }).output(:quote)).to eq(7)
    end

    it "rejects graphs without a unique typed output and does not invoke callables" do
      calls = []
      empty = Class.new(Igniter::Contract) { define { compute(:price, returns: Cents) { calls << 1 } } }
      untyped = Class.new(Igniter::Contract) do
        define do
          compute(:price) { calls << 1 }
          output :price
        end
      end
      duplicate = Class.new(Igniter::Contract) do
        define do
          compute(:price, returns: Cents) { calls << 1 }
          output :price, Cents
          output :price, Cents
        end
      end
      [empty, untyped, duplicate].each do |source|
        expect { env.compile { compute :quote, source } }.to raise_error(Igniter::Contracts::ValidationError)
      end
      expect(calls).to be_empty
    end

    it "checks whole-port bindings and rejects mixed invocation paths" do
      [{}, { fee: :missing }, { fee: :base, extra: :base }, { fee: 1 }].each do |mapping|
        expect do
          env.compile do
            input :base, Cents
            compute :quote, Pricing, **mapping
          end
        end.to raise_error(Igniter::Contracts::ValidationError)
      end
      expect { env.compile { compute(:quote, Pricing, fee: :base) { 0 } } }.to raise_error(ArgumentError)
      expect { env.compile { compute :quote, Pricing, builder: :base } }.to raise_error(ArgumentError, /builder/)
      recursive = Class.new(Igniter::Contract)
      recursive.define { compute :again, recursive }
      expect { env.compile { compute :quote, recursive } }.to raise_error(Igniter::Contracts::ValidationError, /recursive/)
    end

    it "keeps the path of the failing child output without executing its consumer" do
      broken = Class.new(Igniter::Contract) do
        define do
          compute(:price, returns: Cents) { "secret" }
          output :price, Cents
        end
      end
      graph = env.compile do
        compute :quote, broken
        compute(:total, returns: Cents) { |quote:| raise "consumed #{quote}" }
        output :total, Cents
      end
      expect { env.execute(graph, inputs: {}) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.path).to eq(%i[quote price])
        expect(error.message).not_to include("secret")
      end
    end

    it "does not allow a custom invoker to substitute unchecked child values" do
      expect do
        env.compile do
          input :fee, Cents
          compose :quote, contract: Pricing, inputs: [:fee], output: :price, via: ->(**) { raise "invoked" }
          output :quote, Cents
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /local invocation/)
    end

    it "fails closed for execution paths that bypass inline admission" do
      extensions = Igniter::Extensions::Contracts
      environment = Igniter::Contracts.with(extensions::IncrementalPack, extensions::SagaPack)
      graph = Pricing.compile(profile: environment.profile)
      expect do
        extensions::IncrementalPack.session(environment, compiled_graph: graph)
      end.to raise_error(Igniter::Contracts::Error, /Incremental.*typed ports/)
      expect do
        extensions::SagaPack.run(environment, compiled_graph: graph, inputs: {}, compensations: {})
      end.to raise_error(Igniter::Contracts::Error, /Saga.*typed ports/)
    end
  end
end
