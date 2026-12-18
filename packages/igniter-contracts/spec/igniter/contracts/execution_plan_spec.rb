# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module PlannedFinishes
  class Answer < Igniter::Variant
    case_of :early, "Early result.", value: Integer
    case_of :normal, "Normal result.", value: Integer
  end

  RSpec.describe "Compiled execution segments" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::FlowControlPack) }

    it "separates a guard from its payload and carries only prepared work across a miss" do
      graph = env.compile do
        input :start, Integer
        compute(:base, returns: Integer) { |start:| start + 1 }
        compute(:optional, returns: Integer) { |base:| base * 3 }
        compute(:check, returns: Integer) { |base:| base * 2 }
        compute(:value, returns: Integer) { |check:, optional:| check + optional }
        compute(:unused, returns: Integer) { raise "unrequested" }

        output :answer, Answer do
          finish(:first, outcome: :early, inputs: { value: :value }) { |check:| raise "guard #{check}" }
          finish :normal, inputs: { value: :optional }
        end
      end

      plan = graph.execution_plan
      expect(plan.output).to equal(graph.operations.last)
      expect(plan.segments.map { |segment| segment.finish.name }).to eq(%i[first normal])
      expect(graph.describe.fetch(:execution_plan)).to eq(
        output: :answer, segments: [
          { finish: :first, prepare: %i[base check], materialize: %i[optional value] },
          { finish: :normal, prepare: [], materialize: [:optional] }
        ]
      )
      first, last = plan.segments
      expect(first.materialize.first).to equal(last.materialize.first)
      expect(first.finish.attribute(:depends_on)).to eq(%i[check value])
      expect(first.prepare + first.materialize).to all(satisfy { |op| graph.operations.include?(op) })
      expect(JSON.generate(plan.to_h)).not_to match(/callable|Proc|0x/)
    end

    it "uses stable producer order for shared and projected dependencies, independent of binding order" do
      record = Class.new(Igniter::Record) { field :amount, Integer }
      graph = env.compile do
        source = compute(:source, returns: record) { { amount: 1 } }
        compute(:left, returns: Integer, inputs: { n: source.amount }) { |n:| n }
        compute(:right, returns: Integer, inputs: { n: source.amount }) { |n:| n }
        compute(:total, returns: Integer) { |right:, left:| left + right }
        output :answer, Answer do
          finish(:early, inputs: { value: source.amount }) { false }
          finish :normal, inputs: { value: :total }
        end
      end

      early, normal = graph.execution_plan.segments
      expect(early.materialize.map(&:name)).to eq([:source])
      expect(normal.materialize.map(&:name)).to eq(%i[source left right total])
      expect(normal.materialize.first).to equal(early.materialize.first)
    end

    it "excludes admitted inputs and does not repeat a guard producer in the selected payload" do
      graph = env.compile do
        input :n, Integer
        compute(:value, returns: Integer) { |n:| n + 1 }
        output :answer, Answer do
          finish(:early, inputs: [:value]) { |n:, value:| value > n }
          finish :normal, inputs: { value: :n }
        end
      end
      first, last = graph.execution_plan.segments
      expect(first.prepare.map(&:name)).to eq([:value])
      expect(first.materialize).to be_empty
      expect(last.prepare + last.materialize).to be_empty
      expect(graph.execution_plan).to be_frozen
      expect(graph.execution_plan.segments).to be_frozen
      expect(first).to be_frozen
      expect { first.prepare.clear }.to raise_error(FrozenError)
      expect { first.materialize << first.finish }.to raise_error(FrozenError)
      expect { graph.describe[:execution_plan][:segments].first[:prepare].clear }.to raise_error(FrozenError)
    end

    it "keeps plain, direct and raw outputs outside typed finish planning" do
      direct = env.compile do
        input :answer, Answer
        output :answer, Answer
      end
      raw = env.compile do
        input :n
        finish(:early, depends_on: :n) { |n:| { n: 0 } if n.negative? }
        output :n
      end
      [direct, raw].each do |graph|
        expect(graph.execution_plan).to be_nil
        expect(graph.describe).not_to have_key(:execution_plan)
      end
    end
  end
end
