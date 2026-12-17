# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

RSpec.describe "Explaining a completed contract" do
  it "keeps the executed rules, observed counts and taken exit without repeating work" do
    calls = []
    kernel = Igniter::Contracts.build_kernel(Igniter::Contracts::FlowControlPack)
    kernel.effects.register(:lookup, lambda do |invocation:|
      calls << :lookup
      invocation.payload
    end)
    contract = Class.new(Igniter::Contract)
    contract.profile = kernel.finalize
    contract.define do
      purpose "Check stock."
      rule :stock, "Look up inventory.", observe: :count
      rule :price, "Quote the items."
      input :items
      effect(:stock, using: :lookup, depends_on: :items) { |items:| items }
      finish :empty, depends_on: :stock do |stock:|
        calls << :decision
        { state: :sold_out } if stock.empty?
      end
      compute(:price) { calls << :price }
      const :state, :ready
      output :state do
        outcome :sold_out, "Nothing available.", via: :empty
        outcome :ready, "In stock."
      end
    end

    items = []
    result = contract.execute(items: items)
    items << "private"
    contract.define { raise "must not recompile" }
    info = result.explain
    expect(info[:purpose]).to eq("Check stock.")
    expect(info[:outcomes][:state]).to eq(code: :sold_out, description: "Nothing available.", status: :matched)
    expect(info[:finished_by]).to eq(:empty)
    steps = [
      { node: :stock, kind: :effect, status: :done, rule: "Look up inventory.", count: 0 },
      { node: :empty, kind: :finish, status: :return }
    ]
    expect(info[:steps]).to eq(steps)
    expect(info[:skipped]).to eq(%i[price state])
    expect(JSON.generate(info)).not_to match(/private|Quote the items|Proc|profile_fingerprint/)
    expect(result.explain).to eq(info)
    expect(calls).to eq(%i[lookup decision])
  end

  it "only observes explicit counters and never asks an application object to compute them" do
    collection = { private: "secret" }
    def collection.length = raise("do not dispatch")
    contract = Class.new(Igniter::Contract)
    contract.define do
      rule :items, "Count the collection.", observe: :count
      rule :copy, "Unobserved."
      input :items
      compute(:copy, depends_on: :items) { |items:| items }
      output :copy
    end
    instance = contract.new(items: collection)
    info = instance.explain
    collection.clear
    expect(info[:steps].first[:count]).to eq(1)
    expect(info[:steps].last).not_to have_key(:count)
    expect { info[:steps].first[:count] = 4 }.to raise_error(FrozenError)
    instance.update_inputs(items: [])
    expect(instance.explain[:steps].first[:count]).to eq(0)
    expect(info[:steps].first[:count]).to eq(1)
  end

  it "does not enumerate objects, dump arbitrary values or claim an undeclared outcome" do
    opaque = Object.new
    def opaque.count = raise("no query")
    def opaque.size = raise("no query")
    result = Igniter::Contracts.with.run(inputs: { opaque: opaque }) do
      rule :lookup, "Load lazily.", observe: :count
      input :opaque
      compute(:lookup, depends_on: :opaque) { |opaque:| opaque }
      const :state, "private"
      output :state do
        outcome :ready, "Ready."
      end
    end
    info = result.explain
    expect(info[:steps].first).not_to have_key(:count)
    expect(info[:outcomes][:state]).to eq(status: :undeclared)
    expect(JSON.generate(info)).not_to match(/private|Ready\.|Object/)
  end

  it "reports drift rather than attributing the wrong exit's explanation" do
    run = Igniter::Contracts.with(Igniter::Contracts::FlowControlPack).run(inputs: {}) do
      finish(:expected) { nil }
      finish(:actual) { { state: :none } }
      const :state, :ok
      output :state do
        outcome :none, "Wrong reason.", via: :expected
      end
    end
    expect(run.explain[:finished_by]).to eq(:actual)
    expect(run.explain[:steps].map { |s| s[:status] }).to eq(%i[pass return])
    expect(run.explain[:outcomes][:state]).to eq(code: :none, status: :exit_mismatch, expected_via: :expected)
  end

  it "does not turn arbitrary callbacks into observers" do
    expect do
      Igniter::Contracts.compile do
        rule :secret, "Never sample.", observe: :value
        input :secret
      end
    end.to raise_error(ArgumentError, /observe/)
  end
end
