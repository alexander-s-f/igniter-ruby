# frozen_string_literal: true

require_relative "../../spec_helper"

module BookingCollections
  class NormalizedServices < Igniter::Collection
    base Igniter::List[Symbol]
    purpose "Price each service once, in canonical order."
    must(:sorted_unique) { |ids| ids.each_cons(2).all? { |left, right| left < right } }
  end

  class Selection < Igniter::Record
    field :services, NormalizedServices
  end

  RSpec.describe Igniter::Collection do
    let(:contracts) { Igniter::Contracts }
    let(:invalid) { Igniter::Types::DefinitionError }

    it "describes a sealed nominal collection and leaves normalization to the producer" do
      expect(NormalizedServices.describe).to include(
        kind: :collection, base: "List[Symbol]", purpose: /canonical/, rules: [:sorted_unique]
      )
      expect(NormalizedServices.check([]).value!).to eq([])
      raw = %i[washer dryer washer]
      failure = NormalizedServices.check(raw)
      expect(failure.violation).to have_attributes(type: NormalizedServices.name, rule: :sorted_unique, code: :rule_failed)
      expect(failure.explain.to_s).not_to include("washer")
      expect(raw).to eq(%i[washer dryer washer])
      expect(raw).not_to be_frozen
    end

    it "checks the list and its elements before predicates and preserves the first bad path" do
      expect(Selection.build(services: nil).violation).to have_attributes(
        type: NormalizedServices.name, path: [:services], code: :wrong_type
      )
      expect(Selection.build(services: [:dryer, "washer"]).violation).to have_attributes(
        type: "Symbol", path: [:services, 1], code: :wrong_type
      )
      expect(Selection.build(services: %i[washer dryer]).violation).to have_attributes(
        type: NormalizedServices.name, path: [:services], rule: :sorted_unique
      )
    end

    it "passes a frozen snapshot to rules and does not touch the caller's array" do
      calls = []
      names = Class.new(described_class) do
        base Igniter::NonEmptyList[String]
        must(:first) { |values| calls << values }
        must(:second) { |values| !values.first.empty? }
      end
      names.describe
      expect(names.check([]).violation.code).to eq(:empty_list)
      expect(names.check([false]).violation.path).to eq([0])
      expect(calls).to be_empty
      raw = [+"North"]
      result = names.check(raw)
      list = result.value!
      raw.first.clear
      raw.clear
      expect(list).to be_an_instance_of(Array)
      expect(list).to eq(["North"])
      expect([list, list.first]).to all(be_frozen)
      2.times { result.explain }
      expect(calls.length).to eq(1)
      expect(calls.first).to equal(list)
    end

    it "rejects invalid definitions and seals a collection when a record references it" do
      expect { Class.new(described_class).describe }.to raise_error(invalid)
      [Array, String, Igniter::Option[Symbol], NormalizedServices].each do |type|
        expect { Class.new(described_class) { base type } }.to raise_error(invalid)
      end
      type = Class.new(described_class) { base Igniter::List[Integer] }
      expect { type.base(Igniter::List[String]) }.to raise_error(invalid)
      expect { type.must(:invalid) { |items:| items.empty? } }.to raise_error(invalid)
      type.must(:present, &:any?)
      expect { type.must(:present, &:any?) }.to raise_error(invalid)
      Class.new(Igniter::Record) { field :ids, type }
      expect { type.must(:late, &:any?) }.to raise_error(invalid, /sealed/)
      expect { Class.new(type) }.to raise_error(invalid)
    end

    it "does not promote a list, another refinement or a nested base to a named output" do
      other = Class.new(described_class) do
        base Igniter::List[Symbol]
        must(:sorted_unique) { |ids| ids.each_cons(2).all? { |left, right| left < right } }
      end
      [Igniter::List[Symbol], Igniter::NonEmptyList[Symbol], other].each do |type|
        report = contracts.compilation_report do
          input :ids, type
          output :ids, NormalizedServices
        end
        expect(report.findings.map(&:code)).to eq([:port_type_mismatch])
      end
      expect do
        contracts.compile do
          input :options, Igniter::Option[Igniter::List[Symbol]]
          output :options, Igniter::Option[NormalizedServices]
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /Option/)
    end

    it "can forget a refinement only to its declared base, without rechecking the array" do
      checks = 0
      ids = Class.new(described_class) do
        base Igniter::List[Integer]
        must(:sorted) do |values|
          checks += 1
          values.each_cons(2).all? { |a, b| a <= b }
        end
      end
      graph = contracts.compile do
        input :values, ids
        output :values, Igniter::List[Integer]
      end
      expect(checks).to eq(0)
      run = contracts.execute(graph, inputs: { values: [1, 2] })
      expect(run.output(:values)).to equal(run.state.fetch(:values))
      expect(checks).to eq(1)

      [Igniter::List[Symbol], Igniter::NonEmptyList[Integer]].each do |wrong|
        report = contracts.compilation_report do
          input :values, ids
          output :values, wrong
        end
        expect(report.findings.map(&:code)).to eq([:port_type_mismatch])
      end
    end

    it "rechecks a fresh Ruby return and rejects a broken normalization before publication" do
      graph = contracts.compile do
        input :ids, Igniter::List[Symbol]
        compute(:selection, returns: Selection) { |ids:| { services: ids } }
        output :selection, Selection
      end
      expect { contracts.execute(graph, inputs: { ids: %i[washer washer] }) }
        .to raise_error(Igniter::Types::AdmissionError) do |error|
          expect(error.violation).to have_attributes(path: %i[selection services], rule: :sorted_unique)
        end
    end

    it "never treats a finish payload as a new boundary to manufacture a refinement" do
      answer = Class.new(Igniter::Variant) do
        case_of :ready, "Selection.", ids: NormalizedServices
      end
      env = contracts.with(Igniter::Contracts::FlowControlPack)
      graph = lambda do |type|
        env.compile do
          input :ids, type
          finish :ready, inputs: [:ids]
          output :answer, answer
        end
      end
      expect { graph.call(Igniter::List[Symbol]) }.to raise_error(Igniter::Contracts::ValidationError, /NormalizedServices/)
      run = env.execute(graph.call(NormalizedServices), inputs: { ids: [:washer] })
      expect(run.output(:answer).ids).to equal(run.state.fetch(:ids))
    end
  end
end
