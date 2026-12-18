# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe "Typed compute callables" do
  let(:contracts) { Igniter::Contracts }

  it "keeps explicit order, including an explicit empty list, and never fills missing keywords" do
    service = ->(fee:, tax:) { fee + tax }
    plan = contracts.compile do
      input :fee, Integer
      input :tax, Integer
      compute :total, returns: Integer, depends_on: %i[tax fee], call: service
      output :total, Integer
    end
    expect(plan.operations[2].attribute(:depends_on)).to eq(%i[tax fee])
    expect(contracts.execute(plan, inputs: { fee: 5, tax: 3 }).output(:total)).to eq(8)

    report = contracts.compilation_report do
      input :fee, Integer
      input :tax, Integer
      compute :total, returns: Integer, depends_on: [], call: service
    end
    expect(report.compiled_graph).to be_nil
    expect(report.findings.first.metadata[:missing]).to eq(%i[fee tax])
  end

  it "infers required keys from a service, callable object, Method or Proc without executing it" do
    calls = []
    fn = lambda do |fee:, tax:|
      calls << :quote
      fee + tax
    end
    service = Class.new do
      define_singleton_method(:call, &fn)
      define_method(:call, &fn)
    end
    [service, service.new, service.method(:call), fn].each do |target|
      calls.clear
      plan = contracts.compile do
        input :tax, Integer
        input :fee, Integer
        compute :total, returns: Integer, call: target
        output :total, Integer
      end
      expect(plan.operations[2].attribute(:depends_on)).to eq(%i[fee tax]).and be_frozen
      expect(calls).to be_empty
      expect(contracts.execute(plan, inputs: { fee: 2, tax: 3 }).output(:total)).to eq(5)
      expect(calls).to eq([:quote])
    end
  end

  it "reports missing, unexpected and positional arguments on the named node" do
    report = contracts.compilation_report do
      input :city, String
      compute :quote, returns: Integer, depends_on: :city, call: ->(fee, zip:) { fee + zip.size }
    end
    expect(report.compiled_graph).to be_nil
    issue = report.findings.fetch(0)
    expect(issue.code).to eq(:port_argument_mismatch)
    expect(issue.subjects).to eq([:quote])
    expect(issue.metadata).to include(missing: [:zip], unexpected: [:city], positional: [:fee])
    expect(issue.message).to include("compute :quote", "missing: zip", "unexpected: city", "positional: fee")
  end

  it "requires an explicit choice for defaults and keyword rest, even when a port has the same name" do
    quote = ->(fee:, tax: 0) { fee + tax }
    report = contracts.compilation_report do
      input :fee, Integer
      input :tax, Integer
      compute :total, returns: Integer, call: quote
      compute(:copy, returns: Integer) { |**values| values.fetch(:fee) }
    end
    expect(report.compiled_graph).to be_nil
    expect(report.findings.map(&:subjects)).to eq([[:total], [:copy]])
    expect(report.findings.map(&:code)).to all(eq(:explicit_dependencies_required))
    expect(report.findings.map { |issue| issue.metadata[:ambiguous] }).to eq([[:tax], [:**]])
    expect(report.findings.map(&:message)).to all(include("depends_on:"))

    run = contracts.with.run(inputs: { fee: 5, tax: 3 }) do
      input :fee, Integer
      input :tax, Integer
      compute :base, returns: Integer, depends_on: :fee, call: quote
      compute :total, returns: Integer, depends_on: %i[fee tax], call: quote
      compute(:copy, returns: Integer, depends_on: [:base]) { |**values| values.fetch(:base) }
      output :total, Integer
      output :copy, Integer
    end
    expect(run.outputs.to_h).to eq(total: 8, copy: 5)
  end

  it "can explicitly choose defaults instead of reading graph inputs" do
    run = contracts.with.run(inputs: { fee: 9 }) do
      input :fee, Integer
      compute :price, returns: Integer, depends_on: [], call: ->(fee: 5) { fee }
      output :price, Integer
    end
    expect(run.output(:price)).to eq(5)
  end

  it "checks a block against the same explicit list and reports a missing injected keyword" do
    report = contracts.compilation_report do
      input :fee, Integer
      compute(:total, returns: Integer, depends_on: :fee) { |tax:| tax }
      compute :quote, returns: Integer, rejects: { low: "Too low." }, call: ->(fee:) { fee }
    end
    expect(report.findings.map(&:metadata)).to eq([{ missing: [:tax], unexpected: [:fee] }, { unexpected: [:evidence] }])
  end

  it "does not infer edges for untyped computes or replace the missing callable diagnostic" do
    plan = contracts.compile do
      input :fee
      compute :quote, call: ->(fee: 0) { fee }
      output :quote
    end
    expect(contracts.execute(plan, inputs: { fee: 9 }).output(:quote)).to eq(0)
    report = contracts.compilation_report { compute :quote, returns: Integer, call: Object.new }
    expect(report.findings.map(&:code)).to eq([:missing_compute_callable])
  end

  it "injects evidence only for a node with rejects:" do
    run = contracts.with.run(inputs: { evidence: 2 }) do
      input :evidence, Integer
      compute :fee, returns: Integer, call: ->(evidence:) { evidence }
      compute :quote, returns: Integer, rejects: { low: "Too low." }, call: lambda { |fee:, evidence:|
        evidence.reject(:low) if fee < 5
        fee
      }
      output :quote, Integer
    end
    expect(run.output(:quote)).to eq(2)
    expect(run.compiled_graph.operations[2].attribute(:depends_on)).to eq([:fee])
    expect(run.explain[:steps].last.dig(:rejections, :low, :count)).to eq(1)
  end

  it "uses inferred edges in ordinary dependency checks" do
    report = contracts.compilation_report do
      compute :fee, returns: Integer, call: ->(total:) { total }
      compute :total, returns: Integer, call: ->(fee:) { fee }
    end
    expect(report.findings.map(&:code)).to include(:forward_reference, :dependency_cycle)
  end

  it "rejects two implementations instead of silently discarding call:" do
    expect do
      contracts.compile do
        compute(:total, returns: Integer, call: -> { 5 }) { 6 }
      end
    end.to raise_error(ArgumentError, /compute :total.*call:.*block/)
  end
end
