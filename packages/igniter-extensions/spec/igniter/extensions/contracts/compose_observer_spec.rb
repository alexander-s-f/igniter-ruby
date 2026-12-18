# frozen_string_literal: true

require_relative "../../../spec_helper"

RSpec.describe "Observed local composition" do
  let(:env) { Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack) }
  let(:child) do
    Class.new(Igniter::Contract) do
      define do
        input :fee, Integer
        compute(:quote, returns: Integer) { |fee:| fee if fee.positive? }
        output :quote, Integer
      end
    end
  end
  let(:plan) do
    quote = child
    env.compile do
      input :fee, Integer
      compute(:quote, quote, fee: :fee)
      output :quote, Integer
    end
  end

  it "nests child events inside the parent operation without capturing a separate execution" do
    events = []
    nested = []
    graph = plan
    listener = lambda do |event|
      events << event
      env.execute(graph, inputs: { fee: 2 }, observer: nested.method(:<<)) if event[:kind] == :compose && event[:status] == :started
    end
    result = env.execute(graph, inputs: { fee: 1 }, observer: listener)
    expect(result.output(:quote)).to eq(1)
    expect(events).to eq(nested)
    expected = [
      [[:fee], :input, :started], [[:fee], :input, :completed],
      [[:quote], :compose, :started],
      [%i[quote fee], :input, :started], [%i[quote fee], :input, :completed],
      [%i[quote quote], :compute, :started], [%i[quote quote], :compute, :completed],
      [%i[quote quote], :output, :started], [%i[quote quote], :output, :completed],
      [[:quote], :compose, :completed],
      [[:quote], :output, :started], [[:quote], :output, :completed]
    ]
    expect(events.map { |event| event.values_at(:path, :kind, :status) }).to eq(expected)
    expect(result.explain).to eq(env.execute(graph, inputs: { fee: 1 }).explain)
  end

  it "fails the child and its enclosing composition, without replacing the original violation" do
    events = []
    expect { env.execute(plan, inputs: { fee: 0 }, observer: events.method(:<<)) }.to raise_error(Igniter::Types::AdmissionError) do |error|
      expect(error.violation.path).to eq(%i[quote quote])
    end
    failures = events.last(2).map { |event| event.values_at(:kind, :status, :path) }
    expect(failures).to eq([[:compute, :failed, %i[quote quote]], [:compose, :failed, [:quote]]])
    expect(events.map { |event| event[:kind] }).not_to include(:output)
  end
end
