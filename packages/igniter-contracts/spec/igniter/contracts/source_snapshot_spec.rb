# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module SourceSnapshotExample
  class Criteria < Igniter::Record
    field :services, Igniter::List[Integer]
  end

  class Search < Igniter::Source
    field :zip, Igniter::Option[String]
    field :criteria, Criteria
    fact :count, Integer
  end

  class Result < Igniter::Variant
    case_of :idle, "No search."
    case_of :matched, "Available.", services: Igniter::List[Integer], count: Integer
  end

  RSpec.describe "Source snapshots" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack) }
    let(:graph) do
      env.compile do
        search = input :search, Search
        output :result, Result do
          finish(:idle) { |search:| search.zip.nil? || search.criteria.services.empty? || search.count.zero? }
          finish :matched, inputs: { services: search.criteria.services, count: search.count }
        end
      end
    end

    it "fixes ordinary fields at bind, shares a lazy fact and reports only actual provider reads" do
      provider = double
      zip = +"private zip"
      services = [12]
      search = Search.bind(provider, zip:, criteria: { services: })
      zip.clear
      services.clear
      expect(provider).to receive(:count).once.and_return(1)
      run = env.execute(graph, inputs: { search: })
      expect(run.output(:result).services).to eq([12])
      expect(run.explain[:steps].first.fetch(:reads)).to eq([{ path: %i[search count], origin: :read }])
      expect(run.explain.dig(:ports, :nodes)).to eq("search.count": :reused)
      report = env.execution_report(graph, inputs: { search: })
      expect(JSON.generate(report.to_h)).not_to include("private zip")
      expect(graph.describe.dig(:types, Search.name)).to include(
        fields: { zip: "Option[String]", criteria: Criteria.name }, facts: { count: "Integer" }
      )
    end

    it "rejects invalid fields at the input port even if the guard would short-circuit" do
      valid = { zip: nil, criteria: { services: [12] } }
      provider = double
      expect(provider).not_to receive(:count)
      [
        [valid.except(:zip), :missing_field, %i[search zip]],
        [valid.merge(extra: true), :unexpected_field, [:search]],
        [valid.merge(criteria: { services: ["12"] }), :wrong_type, [:search, :criteria, :services, 0]]
      ].each do |fields, code, path|
        search = Search.bind(provider, **fields)
        report = env.execution_report(graph, inputs: { search: })
        expect(report.failure).to include(phase: :inputs, category: :admission)
        expect(report.failure[:violation]).to include(code:, path:)
        expect(report.trace).to be_empty
        expect { search.read(:count) }.to raise_error(Igniter::Types::AdmissionError)
      end
      skipped = env.execution_report(graph, inputs: { search: Search.bind(provider, **valid) })
      expect(skipped.explain[:steps].first).to include(reads: [], status: :return)
    end

    it "supports field-only projections and mixed bindings without treating fields as facts" do
      query = env.compile do
        search = input :search, Search
        compute :ids, returns: Igniter::List[Integer], inputs: { ids: search.criteria.services } do |ids:|
          ids.uniq
        end
        compute :price, returns: Integer, inputs: { source: search, zip: search.zip } do |source:, zip:|
          zip == source[:zip] ? source.count : 0
        end
        output :result, Result do
          finish(:idle) { |price:| price.zero? }
          finish :matched, inputs: { services: :ids, count: :price }
        end
      end
      expect(query.describe.dig(:execution_plan, :readers)).to eq(price: [:search])
      search = Search.bind(double(count: 2), zip: "10001", criteria: { services: [12, 12] })
      expect(env.execute(query, inputs: { search: }).output(:result).to_h).to eq(tag: :matched, services: [12], count: 2)
    end

    it "rejects collisions between fields and facts and incompatible static projections" do
      fields = Class.new(Igniter::Source) { field :n, Integer }
      facts = Class.new(Igniter::Source) { fact :n, Integer }
      expect { fields.fact(:n, Integer) }.to raise_error(ArgumentError, /duplicate/)
      expect { facts.field(:n, Integer) }.to raise_error(ArgumentError, /duplicate/)
      expect do
        env.compile do
          search = input :search, Search
          output :result, Result do
            finish(:idle) { false }
            finish :matched, inputs: { services: search.criteria.services, count: search.zip }
          end
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /search\.zip: Option\[String\] -> count: Integer/)
    end

    it "does not dispatch a type check to product records on ordinary projection edges" do
      criteria = Class.new(Igniter::Record) do
        field :id, Integer

        def is_a?(type)
          raise "application dispatch" if type == Igniter::Source::Binding

          super
        end
      end
      query = env.compile do
        item = input :item, criteria
        compute(:value, returns: Integer, inputs: { id: item.id }) { |id:| id }
        output :value, Integer
      end
      expect(env.execute(query, inputs: { item: { id: 12 } }).output(:value)).to eq(12)
    end
  end
end
