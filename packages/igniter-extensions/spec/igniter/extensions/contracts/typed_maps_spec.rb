# frozen_string_literal: true

require_relative "../../../spec_helper"

module QuoteBindings
  class Company < Igniter::Record
    field :name, String
  end

  class UsdCents < Igniter::Scalar
    base Integer
  end

  Prices = Igniter::Map[Company, Igniter::Option[UsdCents]]

  class Quote < Igniter::Record
    field :prices, Prices
  end

  RSpec.describe "Typed map bindings" do
    let(:env) { Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack) }

    it "rejects the wrong key or discarded optionality at the child input before computing the map" do
      calls = []
      [Igniter::Map[String, Igniter::Option[UsdCents]], Igniter::Map[Company, UsdCents]].each do |required|
        consumer = Class.new(Igniter::Contract) do
          define do
            input :prices, required
            output :prices, required
          end
        end
        report = env.compilation_report do
          quote = compute(:quote, returns: Quote) { calls << :pricing }
          compute(:selected, consumer, prices: quote.prices)
          output :selected, required
        end
        expect(report.compiled_graph).to be_nil
        expect(report.findings.map(&:code)).to eq([:port_type_mismatch])
        expect(report.findings.first.metadata).to include(source: %i[quote prices], target: :prices,
                                                          actual: Prices.name, expected: required.name)
      end
      expect(calls).to be_empty
    end

    it "reuses the exact projected map including the key identities and original admission" do
      checks = []
      company = Class.new(Igniter::Record) do
        field :name, String
        must(:valid) { |name:| checks << name }
      end
      cents = Class.new(Igniter::Scalar) do
        base Integer
        must(:valid) { |value| checks << value }
      end
      prices = Igniter::Map[company, Igniter::Option[cents]]
      record = Class.new(Igniter::Record) { field :prices, prices }
      consumer = Class.new(Igniter::Contract) do
        define do
          input :quotes, prices
          output :quotes, prices
        end
      end
      plan = env.compile do
        input :company, company
        quote = compute(:quote, returns: record) { |company:| { prices: { company => 0 } } }
        compute(:selected, consumer, quotes: quote.prices)
        output :selected, prices
      end
      expect(checks).to be_empty
      run = env.execute(plan, inputs: { company: { name: "North" } })
      expect(run.output(:selected)).to equal(run.state.fetch(:quote).prices)
      expect(run.output(:selected).fetch(run.state.fetch(:company))).to eq(0)
      2.times { expect(run.explain.to_s).not_to include("North") }
      expect(checks).to eq(["North", 0])
    end
  end
end
