# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module TypedSourceExample
  class Counts < Igniter::Source
    fact :total, Integer
  end

  class Outcome < Igniter::Variant
    case_of :stop, "No count needed."
    case_of :done, "Read the count.", value: Integer
  end

  RSpec.describe "Typed source facts" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack) }
    let(:graph) do
      env.compile do
        source :counts, Counts, only: [:total]
        input :limit, Integer
        output :result, Outcome do
          finish(:stop) { |limit:| limit.zero? }
          finish :done, inputs: { value: :total }
        end
      end
    end

    it "schedules a typed producer, never a lazy ordinary input" do
      info = graph.describe
      expect(info[:ports][:nodes]).to eq(total: "Integer")
      expect(info[:types][Counts.name][:kind]).to eq(:source)
      expect(info[:execution_plan][:segments].last).to eq(finish: :done, prepare: [], materialize: [:total])
      provider = double
      expect(provider).not_to receive(:total)
      counts = Counts.bind(provider)
      expect(env.execute(graph, inputs: { counts:, limit: 0 }).explain[:skipped]).to include(:total)
      report = env.execution_report(graph, inputs: { counts:, limit: "1" })
      expect(report.trace).to be_empty
      expect(report.failure).to include(phase: :inputs, category: :admission)
    end

    it "shares admission of zero between graphs, not between bindings" do
      checks = 0
      count = Class.new(Igniter::Scalar) do
        base Integer
        must(:nonnegative) do |n|
          checks += 1
          n >= 0
        end
      end
      schema = Class.new(Igniter::Source) { fact :size, count }
      graphs = 2.times.map do
        env.compile do
          source :data, schema, only: [:size]
          compute(:value, returns: Integer) { |size:| size }
          output :result, Outcome do
            finish(:stop) { |size:| size.negative? }
            finish :done, inputs: [:value]
          end
        end
      end
      provider = double
      expect(provider).to receive(:size).twice.and_return(0, 2)
      schema.bind(provider) do |data|
        first = env.execute(graphs.first, inputs: { data: })
        expect(first.outputs.fetch(:result).value).to eq(0)
        expect(first.explain.dig(:ports, :nodes, :size)).to eq(:read)
        report = env.execution_report(graphs.last, inputs: { data: })
        expect(report.plan.find { |row| row[:kind] == :fact }).to include(origin: :reused, depends_on: [:data])
        expect(report.trace).to include(hash_including(kind: :fact, origin: :reused))
        expect(checks).to eq(1)
      end
      second = env.execute(graphs.first, inputs: { data: schema.bind(provider) })
      expect(second.outputs.fetch(:result).value).to eq(2)
      expect(checks).to eq(2)
    end

    it "pins failures and rejects wrong types at the fact, without retaining raw values in reports" do
      [[:execution, RuntimeError.new("private detail")], [:admission, "private detail"]].each do |category, fault|
        provider = double
        expect(provider).to receive(:total).once do
          raise fault if fault.is_a?(Exception)

          fault
        end
        counts = Counts.bind(provider)
        2.times do
          report = env.execution_report(graph, inputs: { counts:, limit: 1 })
          expect(report.failure).to include(category: category, path: [:total], kind: :fact)
          expect(report.explain[:steps].last).to include(node: :total, status: :failed)
          expect(JSON.generate(report.to_h)).not_to include("private detail")
        end
      end
    end

    it "does not confuse an unrequested fact with an admitted nil" do
      optional = Igniter::Option[Integer]
      schema = Class.new(Igniter::Source) { fact :maybe, optional }
      query = env.compile do
        source :data, schema, only: [:maybe]
        input :fallback, Integer
        output :result, Outcome do
          finish(:stop) { |maybe:| maybe.nil? }
          finish :done, inputs: { value: :fallback }
        end
      end
      provider = double
      expect(provider).to receive(:maybe).once.and_return(nil)
      data = schema.bind(provider)
      expect(env.execute(query, inputs: { data:, fallback: 1 }).finished_by).to eq(:stop)
      expect(env.execute(query, inputs: { data:, fallback: 1 }).explain.dig(:ports, :nodes, :maybe)).to eq(:reused)
    end

    it "checks schema identity, missing bindings and the end of a binding's lifetime up front" do
      closed = Counts.bind(Object.new) { |binding| binding }
      other = Class.new(Igniter::Source) { fact :total, Integer }
      [closed, Object.new, other.bind(Object.new)].each do |counts|
        expect { env.execute(graph, inputs: { counts:, limit: 0 }) }
          .to raise_error(Igniter::Types::AdmissionError, /invalid_source/)
      end
      expect { env.execute(graph, inputs: { limit: 0 }) }.to raise_error(Igniter::Types::AdmissionError, /missing_input/)
      expect { closed.read(:total) }.to raise_error(Igniter::Contracts::Error, /closed/)
    end

    it "rejects unknown and conflicting imports at definition time" do
      expect { env.compile { source :counts, Counts, only: [:typo] } }.to raise_error(ArgumentError, /unknown fact/)
      expect do
        env.compile do
          source :counts, Counts, only: [:total]
          input :total, Integer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /duplicate/)
    end

    it "does not fall back to eager reads or allow a guard to bypass fact admission" do
      expect do
        env.compile do
          source :counts, Counts, only: [:total]
          output :total, Integer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /plannable/)
      expect do
        env.compile do
          source :counts, Counts, only: [:total]
          output :result, Outcome do
            finish(:stop) { |counts:| counts.closed? }
            finish :done, inputs: { value: :total }
          end
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /imported fact/)
    end
  end
end
