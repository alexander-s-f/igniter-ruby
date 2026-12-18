# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

RSpec.describe "Inline execution report" do
  let(:env) { Igniter::Contracts.with(Igniter::Contracts::FlowControlPack) }

  it "joins plan, events and evidence for a single invocation without retaining candidate values" do
    calls = []
    graph = env.compile do
      input :name, String
      rule :names, "Collect names.", observe: :count
      compute :names, returns: Igniter::List[String] do |name:|
        calls << name
        [name]
      end
      output :names, Igniter::List[String]
    end

    report = env.execution_report(graph, inputs: { name: "private" })
    expect(report).to be_frozen
    expect(report).to be_success
    expect(report.trace.map { |event| event[:status] }).to eq(%i[started completed] * 3)
    expect(report.plan.map { |row| row.values_at(:kind, :path, :status) }).to eq(
      [[:input, [:name], :completed], [:compute, [:names], :completed], [:output, [:names], :completed]]
    )
    expect(report.plan[1]).to include(depends_on: [:name], type: "List[String]")
    expect(report.explain[:steps].first).to include(rule: "Collect names.", count: 1)
    expect(report.failure).to be_nil
    2.times { expect(JSON.generate(report.to_h)).not_to include("private", "callable") }
    expect { report.to_h[:plan].first[:path] << :extra }.to raise_error(FrozenError)
    expect { report.plan[1][:type] << "!" }.to raise_error(FrozenError)
    expect(calls).to eq(["private"])
  end

  it "retains only the declared map type and ordinal failure path, not a caller's key or value" do
    graph = env.compile do
      input :fees, Igniter::Map[String, Integer]
      output :fees, Igniter::Map[String, Integer]
    end
    report = env.execution_report(graph, inputs: { fees: { "private-key" => "private-value" } })
    expect(report.failure[:violation][:path]).to eq([:fees, 0, :value])
    expect(JSON.generate(report.to_h)).not_to include("private")
  end

  it "distinguishes typed input rejection from a failed operation" do
    graph = env.compile do
      input :fee, Integer
      output :fee, Integer
    end
    report = env.execution_report(graph, inputs: { fee: "secret" })
    expect(report).to be_failure
    expect(report.trace).to be_empty
    expect(report.plan.map { |row| row[:status] }).to eq(%i[not_run not_run])
    expect(report.explain).to be_nil
    expect(report.failure).to include(phase: :inputs, category: :admission)
    expect(report.failure[:violation]).to include(code: :wrong_type, path: [:fee])
    expect(JSON.generate(report.to_h)).not_to include("secret")
  end

  it "preserves completed evidence when a handler raises, without replaying or copying its exception" do
    calls = []
    error = KeyError.new("secret cause")
    graph = env.compile do
      compute(:start) { 1 }
      compute :price, depends_on: [:start] do |start:|
        calls << start
        raise error
      end
      output :price
    end

    report = env.execution_report(graph, inputs: {})
    expect(report.status).to eq(:failed)
    expect(report.failure).to include(phase: :operation, category: :execution, error_class: "KeyError", kind: :compute, path: [:price])
    expect(report.plan.map { |row| row[:status] }).to eq(%i[completed failed not_run])
    expect(report.explain[:steps].map { |s| s[:status] }).to eq(%i[done failed])
    expect(report.explain[:outcomes]).to be_empty
    expect(report.explain[:skipped]).to be_empty
    expect(JSON.generate(report.to_h)).not_to include("secret cause")
    expect(calls).to eq([1])
    expect { env.execute(graph, inputs: {}) }.to raise_error(KeyError) { |e| expect(e).to equal(error) }
  end

  it "does not mistake an invalid finish payload for an early business return" do
    reply = Class.new(Igniter::Variant) do
      case_of :found, "Visits", visits: Igniter::NonEmptyList[Integer]
    end
    graph = env.compile do
      compute(:visits, returns: Igniter::List[Integer]) { [] }
      finish :found, inputs: [:visits]
      output :result, reply
    end
    report = env.execution_report(graph, inputs: {})
    expect(report.failure[:violation]).to include(code: :empty_list, path: %i[found result found visits])
    expect(report.plan.map { |row| row[:status] }).to eq(%i[completed failed not_run])
    expect(report.explain[:finished_by]).to be_nil
    expect(report.explain[:outcomes]).to be_empty
    expect(report.trace.last).not_to have_key(:decision)
  end
end
