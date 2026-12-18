# frozen_string_literal: true

require_relative "../../spec_helper"

module CallScope
  class SearchResult < Igniter::Variant
    case_of :outside_call_scope, "No company is available to this call."
    case_of :outside_service_area, "No company serves this area."
    case_of :coverage_ready, "Coverage found."
  end

  class Quote < Igniter::Variant
    case_of :priced, "Quote ready.", amount: Integer
  end

  RSpec.describe "Multiple routes to one typed outcome" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::FlowControlPack) }
    let(:search) do
      env.compile do
        input :routing, Symbol
        input :all_count, Integer
        input :visible_count, Integer
        rule :no_visible_locations, "Coverage exists but none is visible to this call."

        output :result, SearchResult do
          finish(:marketing_refused, outcome: :outside_call_scope) { |routing:| routing == :marketing_refused }
          finish(:no_call_center_candidates, outcome: :outside_call_scope) { |routing:| routing == :empty_call_center }
          finish(:outside_service_area) { |all_count:| all_count.zero? }
          finish(:no_visible_locations, outcome: :outside_call_scope) { |visible_count:| visible_count.zero? }
          finish :coverage_ready
        end
      end
    end

    it "describes one public case with all its routes without regrouping the plan" do
      info = search.describe
      cases = info.dig(:outcomes, :result)
      expect(cases.keys).to eq(SearchResult.variants.keys)
      expect(cases[:outside_call_scope]).to eq(
        description: SearchResult.variants[:outside_call_scope].description,
        via: %i[marketing_refused no_call_center_candidates no_visible_locations]
      )
      expect(cases[:outside_call_scope][:via]).to be_frozen
      expect(cases[:coverage_ready][:via]).to eq(:coverage_ready)
      expect(info.dig(:execution_plan, :segments).map { |segment| segment[:finish] }).to eq(
        %i[marketing_refused no_call_center_candidates outside_service_area no_visible_locations coverage_ready]
      )
    end

    it "returns the first match and explains only the winning route on each invocation" do
      [
        [:marketing_refused, 0, 0, :outside_call_scope, :marketing_refused],
        [:empty_call_center, 0, 0, :outside_call_scope, :no_call_center_candidates],
        [:accepted, 0, 0, :outside_service_area, :outside_service_area],
        [:accepted, 2, 0, :outside_call_scope, :no_visible_locations],
        [:accepted, 2, 1, :coverage_ready, :coverage_ready]
      ].each do |routing, all_count, visible_count, tag, winner|
        run = env.execute(search, inputs: { routing:, all_count:, visible_count: })
        expect(run.output(:result).tag).to eq(tag)
        expect(run.finished_by).to eq(winner)
        expect(run.explain.dig(:outcomes, :result)).to eq(
          code: tag, status: :matched, description: SearchResult.variants.fetch(tag).description, via: winner
        )
      end
    end

    it "keeps the individual decisions and the winning rule in the execution report" do
      report = env.execution_report(search, inputs: { routing: :accepted, all_count: 2, visible_count: 0 })
      expect(report.explain.dig(:outcomes, :result, :via)).to eq(:no_visible_locations)
      expect(report.explain[:steps].last).to include(
        node: :no_visible_locations, rule: search.describe.dig(:rules, :no_visible_locations)
      )
      finishes = report.plan.select { |row| row[:kind] == :finish }
      expect(finishes.map { |row| [row[:node], row[:decision] || row[:status]] }).to eq(
        [%i[marketing_refused pass], %i[no_call_center_candidates pass], %i[outside_service_area pass],
         %i[no_visible_locations return], %i[coverage_ready skipped]]
      )
    end

    it "materializes only the selected binding even when the terminal returns the same case" do
      calls = []
      graph = env.compile do
        input :mode, Symbol
        compute :discounted, returns: Integer do
          calls << :discounted
          80
        end
        compute :standard, returns: Integer do
          calls << :standard
          100
        end
        output :quote, Quote do
          finish(:discount, outcome: :priced, inputs: { amount: :discounted }) { |mode:| mode == :discount }
          finish :regular, outcome: :priced, inputs: { amount: :standard }
        end
      end

      expect(env.execute(graph, inputs: { mode: :standard }).output(:quote).amount).to eq(100)
      expect(env.execute(graph, inputs: { mode: :discount }).output(:quote).amount).to eq(80)
      expect(calls).to eq(%i[standard discounted])
    end

    it "checks each binding, even after a valid route covered the case" do
      report = env.compilation_report do
        input :price, Integer
        input :label, String
        finish(:discount, outcome: :priced, inputs: { amount: :price }) { true }
        finish :regular, outcome: :priced, inputs: { amount: :label }
        output :quote, Quote
      end
      expect(report.findings.map(&:code)).to eq([:port_type_mismatch])
      expect(report.findings.first.subjects).to eq([:regular])
    end
  end
end
