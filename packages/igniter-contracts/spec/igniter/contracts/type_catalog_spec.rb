# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module CatalogTypes
  class Cents < Igniter::Scalar
    base Integer
    purpose "Money in cents."
    must(:positive) { |_amount| raise "ran a predicate" }
  end

  class Rates < Igniter::Dictionary
    base Igniter::Map[Symbol, Igniter::Option[Cents]]
  end

  class Visit < Igniter::Record
    field :rates, Rates
    field :starts, Time
    field :ends, Time
    must(:ordered) { |starts:, ends:| raise "evaluated #{starts} and #{ends}" }
  end

  class Availability < Igniter::Variant
    case_of :empty, "No visits."
  end

  class Result < Igniter::Variant
    cases_from Availability, only: [:empty]
    case_of :ready, "Visits.", visits: Igniter::NonEmptyList[Visit]
  end

  RSpec.describe "Type introspection" do
    it "describes individual definitions without extending Ruby native classes" do
      expect(Igniter::Types.describe(Integer)).to eq(name: "Integer", kind: :native)
      expect(Igniter::Types.describe(Visit)).to eq(Visit.describe)
      expect(Igniter::List[Cents].describe).to include(kind: :list, element: Cents.name)
      expect(Rates.base_type.describe).to include(kind: :map, key: "Symbol", value: Igniter::Option[Cents].name)
      expect { Igniter::Types.describe(Hash) }.to raise_error(Igniter::Types::DefinitionError)
    end

    it "indexes port and nested declarations without invoking predicates or producers" do
      graph = Igniter::Contracts.compile do
        input :requests, Igniter::List[Symbol]
        compute(:result, returns: Result) { |requests:| raise "ran with #{requests}" }
        output :result, Result
      end
      info = graph.describe
      catalog = info.fetch(:types)
      result = catalog.fetch(info.dig(:ports, :outputs, :result))
      cases = result.fetch(:variants)
      expect(catalog.fetch(cases.dig(:empty, :origin))).to eq(Availability.describe)
      expect(cases.dig(:ready, :origin)).to eq(Result.name)
      list = catalog.fetch(cases.dig(:ready, :fields, :visits))
      expect(list).to include(kind: :non_empty_list, element: Visit.name)
      visit = catalog.fetch(list.fetch(:element))
      expect(visit[:rule_inputs]).to eq(ordered: %i[starts ends])
      rates = catalog.fetch(visit.dig(:fields, :rates))
      map = catalog.fetch(rates.fetch(:base))
      expect(map).to eq(Rates.base_type.describe)
      cents = catalog.fetch(map.fetch(:value))
      expect(cents).to include(kind: :option, element: Cents.name)
      expect(catalog.fetch(Cents.name)).to include(purpose: "Money in cents.", rules: [:positive])
      expect(catalog.fetch("Integer")).to eq(Igniter::Types.describe(Integer))
      expect(JSON.generate(info)).not_to match(/#<|Proc|predicate|callable/)
      expect { cases[:ready][:fields][:visits].clear }.to raise_error(FrozenError)
      expect { visit[:rule_inputs][:ordered] << :other }.to raise_error(FrozenError)
      expect { catalog.clear }.to raise_error(FrozenError)
    end

    it "distinguishes anonymous declarations, but shares equivalent applied types" do
      a = Class.new(Igniter::Scalar) { base Integer }
      b = Class.new(Igniter::Scalar) { base String }
      graph = Igniter::Contracts.compile do
        input :left, Igniter::List[a]
        input :right, Igniter::List[b]
        output :left, Igniter::List[a]
      end
      info = graph.describe
      types = info.fetch(:types)
      left, right = info.dig(:ports, :inputs).values_at(:left, :right)
      expect(info.dig(:ports, :outputs, :left)).to eq(left)
      expect(left).not_to eq(right)
      expect([left, right].map { |ref| types.fetch(types.fetch(ref)[:element])[:base] }).to eq(%w[Integer String])
      expect(JSON.generate(info)).to eq(JSON.generate(graph.describe))
    end

    it "leaves untyped graphs alone" do
      graph = Igniter::Contracts.compile do
        input :plain
        output :plain
      end
      expect(graph.describe).not_to have_key(:types)
    end
  end
end
