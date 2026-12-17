# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module BookingMaps
  class Company < Igniter::Record
    field :name, String
  end

  class UsdCents < Igniter::Scalar
    base Integer
    must(:nonnegative) { |amount| amount >= 0 }
  end

  Prices = Igniter::Map[Company, Igniter::Option[UsdCents]]

  RSpec.describe Igniter::Map do
    let(:company) { Company.build!(name: "North") }
    let(:other) { Company.build!(name: "North") }
    let(:contracts) { Igniter::Contracts }

    it "keeps admitted record keys by identity and distinguishes absent, unknown and zero" do
      quotes = {}.compare_by_identity
      quotes[company] = nil
      quotes[other] = 0
      result = Prices.check(quotes).value!
      quotes.clear
      expect(result).to be_an_instance_of(Hash)
      expect(result).to be_frozen
      expect(result).to be_compare_by_identity
      expect(result.fetch(company)).to be_nil
      expect(result.fetch(other)).to eq(0)
      expect(result.keys.first).to equal(company)
      expect { result.fetch(Company.build!(name: "North")) }.to raise_error(KeyError)
      expect { result[company] = 100 }.to raise_error(FrozenError)
      expect(Prices.check({}).value!).to be_empty
    end

    it "requires already admitted record keys instead of constructing a new identity" do
      error = Prices.check({ { name: "North" } => 10 }).violation
      expect(error).to have_attributes(path: [0, :key], type: Company.name, code: :unadmitted_key)
      expect(Prices.check([]).violation.code).to eq(:wrong_type)
    end

    it "copies scalar keys and nested values, discards defaults and rejects key collisions" do
      type = described_class[String, Igniter::List[String]]
      raw = Hash.new { raise "do not run the caller's default" }.compare_by_identity
      key = +"North"
      name = +"Ari"
      raw[key] = [name]
      snapshot = type.check(raw).value!
      expect(snapshot).not_to be_compare_by_identity
      expect(snapshot["missing"]).to be_nil
      expect([snapshot, snapshot.keys.first, snapshot["North"], snapshot["North"].first]).to all(be_frozen)
      raw[+"North"] = []
      expect(type.check(raw).violation).to have_attributes(code: :duplicate_key, path: [1, :key])
      key.clear
      name.clear
      expect(snapshot).to eq("North" => ["Ari"])
    end

    it "reports indexed key and value paths without including keys or candidates" do
      nested = Class.new(Igniter::Record) do
        field :rates, Igniter::Map[String, Igniter::List[UsdCents]]
      end
      bad = nested.build(rates: { "secret" => [0], "private" => [10, -99] })
      expect(bad.violation).to have_attributes(path: [:rates, 1, :value, 1], type: UsdCents.name, rule: :nonnegative)
      expect(JSON.generate(bad.explain)).not_to match(/secret|private|-99/)
      wrong = nested.build(rates: { hidden: [-99] })
      expect(wrong.violation).to have_attributes(type: "String", code: :wrong_type, path: [:rates, 0, :key])
      expect { wrong.value! }.to raise_error(Igniter::Types::AdmissionError) do |e|
        expect(e.message).not_to include("hidden")
      end
    end

    it "checks key and value declarations and cannot infer a key type from a hash" do
      invalid = Igniter::Types::DefinitionError
      expect { Igniter::Map[Symbol] }.to raise_error(ArgumentError)
      [Hash, Igniter::List[Symbol], Igniter::Option[String], Prices].each do |key|
        expect { Igniter::Map[key, Integer] }.to raise_error(invalid)
      end
      expect { Igniter::Map[Company, Hash] }.to raise_error(invalid)
      expect(Prices).to eq(Igniter::Map[Company, Igniter::Option[UsdCents]])
      expect(Prices.name).to eq("Map[BookingMaps::Company, Option[BookingMaps::UsdCents]]")
      expect(Prices.dup).to be_frozen
    end

    it "checks both type arguments invariantly before invoking the producer" do
      calls = []
      same_shape = Class.new(Igniter::Record) { field :name, String }
      [Igniter::Map[same_shape, Igniter::Option[UsdCents]], Igniter::Map[Company, UsdCents],
       Igniter::Map[Company, Igniter::Option[Integer]]].each do |type|
        report = contracts.compilation_report do
          compute(:prices, returns: type) { calls << :pricing }
          output :prices, Prices
        end
        expect(report.findings.map(&:code)).to eq([:port_type_mismatch])
        expect(report.compiled_graph).to be_nil
      end
      expect(calls).to be_empty
    end

    it "preserves nested string keys in runtime results and hash exports" do
      rates = Igniter::Map[String, Igniter::Option[UsdCents]]
      run = contracts.with.run(inputs: { rows: [{ "x" => 42 }] }) do
        input :rows, Igniter::List[rates]
        output :rows, Igniter::List[rates]
      end
      expect(run.output(:rows)).to eq([{ "x" => 42 }])
      expect(run.outputs.to_h.fetch(:rows)).to eq(run.output(:rows))
      expect(run.to_h.dig(:state, :rows)).to eq(run.output(:rows))
    end

    it "checks a dictionary rule only after both sides are admitted and allows forgetting it to its base" do
      checks = []
      sheet = Class.new(Igniter::Dictionary) do
        base Prices
        must(:complete) do |prices|
          checks << prices
          prices.values.none?(&:nil?)
        end
      end
      expect(sheet.describe).to include(kind: :dictionary, base: Prices.name, rules: [:complete])
      expect(sheet.check({ company => -1 }).violation).to have_attributes(path: [0, :value], rule: :nonnegative)
      expect(checks).to be_empty
      expect(sheet.check({ company => nil }).violation.rule).to eq(:complete)
      run = contracts.with.run(inputs: { prices: { company => 0 } }) do
        input :prices, sheet
        output :prices, Prices
      end
      expect(run.output(:prices)).to equal(checks.last)
      expect(run.output(:prices).fetch(company)).to eq(0)
      expect(checks).to all(be_frozen)
      expect(checks.size).to eq(2)
      expect do
        contracts.compile do
          input :prices, Prices
          output :prices, sheet
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /prices/)
      expect { Class.new(Igniter::Dictionary) { base Igniter::List[Integer] } }.to raise_error(Igniter::Types::DefinitionError)
      expect { Class.new(Igniter::Collection) { base Prices } }.to raise_error(Igniter::Types::DefinitionError)
    end

    it "reuses the checked map as a variant payload and does not expose its entries in Explain" do
      answer = Class.new(Igniter::Variant) { case_of :quoted, "Done.", prices: Prices }
      run = contracts.with(Igniter::Contracts::FlowControlPack).run(inputs: { prices: { company => 91_234 } }) do
        input :prices, Prices
        finish :quoted, inputs: [:prices]
        output :answer, answer
      end
      expect(run.output(:answer).prices).to equal(run.state.fetch(:prices))
      expect(JSON.generate(run.explain)).not_to match(/North|91234/)
    end
  end
end
