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

  it "keeps the first failure and the child evidence distinct from the enclosing failure" do
    report = env.execution_report(plan, inputs: { fee: 0 })
    expect(report.failure).to include(path: %i[quote quote], kind: :compute, category: :admission)
    expect(report.explain[:steps].last[:status]).to eq(:failed)
    expect(report.explain.dig(:steps, -1, :child, :steps, -1)).to include(node: :quote, status: :failed)
    expect(report.plan.map { |row| row[:status] }).to eq(%i[completed failed completed failed not_run not_run])
    expect(env.execution_report(plan, inputs: { fee: 1 })).to be_success
  end

  it "does not invent local events for a custom invoker or include its literal bindings" do
    invoker = ->(invocation:) { Igniter::Extensions::Contracts::ComposePack::LocalInvoker.call(invocation: invocation) }
    graph = env.compile do
      compose :quote, inputs: { fee: "private" }, output: :fee, via: invoker do
        input :fee
        output :fee
      end
      output :quote
    end
    report = env.execution_report(graph, inputs: {})
    expect(report).to be_success
    expect(report.plan.map { |row| row[:status] }).to eq(%i[completed unobserved unobserved completed])
    expect(report.trace.map { |event| event[:path] }.uniq).to eq([[:quote]])
    expect(report.to_h.inspect).not_to include("private")
  end
end
