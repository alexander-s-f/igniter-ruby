# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module CallableBindings
  class Criteria < Igniter::Record
    field :services, Igniter::List[Symbol]
    field :at, Time

    def services
      raise "project the admitted field, not a reader"
    end
  end

  class Query < Igniter::Record
    field :criteria, Criteria
  end

  class Coverage < Igniter::Variant
    case_of :outside, "No coverage."
    case_of :covered, "Covered.", providers: Igniter::NonEmptyList[String]
  end

  class Result < Igniter::Variant
    cases_from Coverage, only: [:outside]
    case_of :ready, "Ready.", provider: String
  end

  RSpec.describe "Typed callable bindings" do
    let(:contracts) { Igniter::Contracts }

    it "separates argument names from unique roots and projects frozen state once without readers" do
      calls = []
      fn = lambda do |selected:, time:, cost:, other:|
        calls << [selected, time, cost, other]
        selected.size + cost
      end
      mapping = nil
      graph = contracts.compile do
        query = input :query, Query
        input :fee, Integer
        mapping = { selected: query.criteria.services, time: query.criteria.at, cost: :fee, other: port(:fee) }
        compute :total, returns: Integer, call: fn, inputs: mapping
        output :total, Integer
      end
      mapping.clear
      expect(graph.operations.fetch(2).attribute(:depends_on)).to eq(%i[query fee])
      inputs = graph.describe.dig(:bindings, :total, :inputs)
      expect(inputs).to eq(selected: %i[query criteria services], time: %i[query criteria at], cost: :fee, other: :fee)
      expect(inputs).to be_frozen
      expect(inputs[:selected]).to be_frozen
      expect(JSON.generate(graph.describe)).not_to match(/PortReference|Proc/)
      expect(calls).to be_empty

      q = Query.build!(criteria: { services: [:repair], at: Time.utc(2026) })
      run = contracts.execute(graph, inputs: { query: q, fee: 9 })
      expect(run.output(:total)).to eq(10)
      expect(calls.size).to eq(1)
      expect(calls.first.first).to equal(q.criteria.to_h.fetch(:services))
      expect(calls.first.drop(1)).to eq([q.criteria.at, 9, 9])
    end

    it "validates the mapped keys, not producer names, without inferring omitted keys" do
      report = contracts.compilation_report do
        input :fee, Integer
        compute :price, returns: Integer, inputs: { tax: :fee }, call: ->(fee:) { fee }
      end
      expect(report.compiled_graph).to be_nil
      expect(report.findings.map(&:metadata)).to eq([{ missing: [:fee], unexpected: [:tax] }])
      run = contracts.with.run(inputs: { fee: 9 }) do
        input :fee, Integer
        compute :price, returns: Integer, inputs: {}, call: ->(fee: 5) { fee }
        compute(:copy, returns: Integer, inputs: { subtotal: :price }) { |**args| args.fetch(:subtotal) }
        output :copy, Integer
      end
      expect(run.output(:copy)).to eq(5)
    end

    it "rejects invalid paths and foreign or literal bindings before execution" do
      foreign = nil
      contracts.compile { foreign = input :query, Query }
      report = contracts.compilation_report do
        query = input :query, Query
        compute(:a, returns: String, inputs: { zip: query.criteria.zip }) { |zip:| zip }
        compute(:b, returns: Time, inputs: { at: foreign.criteria.at }) { |at:| at }
        compute(:c, returns: String, inputs: { raw: %i[query criteria] }) { |raw:| raw }
      end
      expect(report.compiled_graph).to be_nil
      expect(report.findings.map(&:code)).to contain_exactly(:invalid_port_projection, :foreign_port_reference, :invalid_port_binding)
      expect(report.findings.find { |f| f.code == :invalid_port_projection }.message).to include("query.criteria.zip", "zip")
    end

    it "uses source ports for missing dependencies, ordering and cycle checks" do
      report = contracts.compilation_report do
        compute(:a, returns: Integer, inputs: { value: :b }) { |value:| value }
        compute(:b, returns: Integer, inputs: { value: :a }) { |value:| value }
        compute(:c, returns: Integer, inputs: { value: :missing }) { |value:| value }
      end
      expect(report.findings.map(&:code)).to include(:forward_reference, :dependency_cycle, :missing_compute_dependencies)
    end

    it "projects only after narrowing and shows the binding even when the callable was skipped" do
      profile = contracts.build_profile(contracts::FlowControlPack)
      calls = []
      choose = lambda do |candidates:|
        calls << candidates
        candidates.first
      end
      plan = Class.new(Igniter::Contract)
      plan.profile = profile
      plan.define do
        coverage = input :coverage, Coverage
        finish :not_covered, coverage.is.outside
        compute :provider, returns: String, call: choose, inputs: { candidates: coverage.providers }
        finish :ready, inputs: [:provider]
        output :result, Result
      end

      path = %i[coverage providers]
      expect(plan.describe.dig(:bindings, :provider)).to eq(inputs: { candidates: path })
      skipped = plan.execution_report(coverage: { tag: :outside })
      row = skipped.plan.find { |entry| entry[:node] == :provider }
      expect(row).to include(status: :skipped, depends_on: [:coverage], bindings: { candidates: path })
      expect(calls).to be_empty
      coverage = Coverage.build!(tag: :covered, providers: ["Acme"])
      result = plan.execute(coverage: coverage)
      expect(result.output(:result).provider).to eq("Acme")
      expect(calls.size).to eq(1)
      expect(calls.first).to equal(coverage.providers)

      grouped = contracts.compile(profile: profile) do
        coverage = input :coverage, Coverage
        compute :provider, returns: String, call: choose, inputs: { candidates: coverage.providers }
        output :result, Result do
          finish :not_covered, coverage.is.outside
          finish :ready, inputs: [:provider]
        end
      end
      expect(grouped.describe).to eq(plan.describe.except(:contract))

      report = contracts.compilation_report(profile: profile) do
        coverage = input :coverage, Coverage
        compute :provider, returns: String, call: choose, inputs: { candidates: coverage.providers }
        output :provider, String
      end
      expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      expect(report.findings.first.message).to include("coverage.providers", "candidates", "finish", "coverage.is.")
    end

    it "reserves the injected keyword, not the source name, and still checks the return" do
      fn = lambda do |fee:, evidence:|
        evidence.reject(:low) if fee < 5
        fee
      end
      run = contracts.with.run(inputs: { evidence: 2 }) do
        input :evidence, Integer
        compute :total, returns: Integer, inputs: { fee: :evidence }, rejects: { low: "Too low." }, call: fn
        output :total, Integer
      end
      expect(run.explain[:steps].last.dig(:rejections, :low, :count)).to eq(1)
      expect do
        contracts.compile do
          input :amount, Integer
          compute :total, returns: Integer, inputs: { evidence: :amount }, rejects: { low: "Too low." }, call: fn
        end
      end.to raise_error(ArgumentError, /reserves evidence/)
      expect do
        contracts.with.run(inputs: { amount: 3 }) do
          input :amount, Integer
          compute(:total, returns: String, inputs: { fee: :amount }) { |fee:| fee }
        end
      end.to raise_error(Igniter::Types::AdmissionError) { |error| expect(error.violation.path).to eq([:total]) }
    end

    it "does not let implicit dependencies or unchecked paths replace an explicit map" do
      fn = ->(fee:) { fee }
      [
        { inputs: { fee: :cost }, depends_on: [] },
        { inputs: { "fee" => :cost } },
        { inputs: [:fee] },
        { inputs: nil },
        { inputs: { fee: :cost }, projections: { fee: %i[cost private] } }
      ].each do |options|
        expect { contracts.compile { compute :price, returns: Integer, call: fn, **options } }
          .to raise_error(ArgumentError, /compute :price.*inputs:/)
      end
      expect { contracts.compile { compute :price, inputs: { fee: :cost }, call: fn } }
        .to raise_error(ArgumentError, /returns:/)
    end
  end
end
