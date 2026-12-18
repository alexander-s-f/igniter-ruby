# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

RSpec.describe "Inline runtime observer" do
  let(:contracts) { Igniter::Contracts }
  let(:events) { [] }
  let(:observer) { events.method(:<<) }

  it "reports immutable node metadata after admission without changing the plan or recording payloads" do
    work = []
    type = Class.new(Igniter::Scalar) do
      base String
      must(:approved) { |value| work << :checked unless value.empty? }
    end
    plan = contracts.compile do
      input :name, String
      compute :copy, returns: type do |name:|
        work << :called
        name
      end
      output :copy, type
    end
    listener = lambda do |event|
      events << event
      work << event[:status] if event[:kind] == :compute
    end
    result = contracts.execute(plan, inputs: { name: "private" }, observer: listener)
    expect(work).to eq(%i[started called checked completed])
    expect(events).to all(be_frozen)
    expect(events.map { |event| event[:path] }).to all(be_frozen)
    expect(events.map { |event| event.values_at(:kind, :status) }).to eq(
      %i[input compute output].product(%i[started completed])
    )
    expect(events[3]).to eq(node: :copy, kind: :compute, path: [:copy], status: :completed)
    expect(JSON.generate(events)).not_to include("private")
    expect(result.output(:copy)).to eq("private")
    expect(result.compiled_graph).to equal(plan)
    plain = contracts.execute(plan, inputs: { name: "private" })
    expect(plain.explain).to eq(result.explain)
    expect(events.size).to eq(6)
  end

  it "does not announce any executed node when typed inputs fail preflight" do
    expect do
      contracts.with.run(inputs: { amount: "bad" }, observer: observer) do
        input :amount, Integer
        output :amount, Integer
      end
    end.to raise_error(Igniter::Types::AdmissionError)
    expect(events).to be_empty
  end

  it "reports a failed compute instead of a successful handler return when admission fails" do
    expect do
      contracts.with.run(inputs: {}, observer: observer) do
        compute(:price, returns: Integer) { "private" }
        output :price, Integer
      end
    end.to raise_error(Igniter::Types::AdmissionError) { |error| expect(error.violation.path).to eq([:price]) }
    expect(events.map { |e| e[:status] }).to eq(%i[started failed])
    expect(events.last).to include(kind: :compute, node: :price, failure: :admission)
    expect(JSON.generate(events)).not_to include("private")
  end

  it "does not complete a finish before admitting its selected nonempty payload" do
    reply = Class.new(Igniter::Variant) do
      case_of :found, "Visits", visits: Igniter::NonEmptyList[Integer]
    end
    expect do
      contracts.with(Igniter::Contracts::FlowControlPack).run(inputs: {}, observer: observer) do
        compute(:visits, returns: Igniter::List[Integer]) { [] }
        finish :found, inputs: [:visits]
        output :result, reply
      end
    end.to raise_error(Igniter::Types::AdmissionError) { |error| expect(error.violation.code).to eq(:empty_list) }
    expect(events.map { |e| e.values_at(:node, :status) }).to eq(
      [%i[found started], %i[visits started], %i[visits completed], %i[found failed]]
    )
    expect(events.last).to include(kind: :finish, node: :found, failure: :admission)
    expect(events.last).not_to have_key(:decision)
  end

  it "keeps observer errors out of the business result and preserves the original exception" do
    failure = KeyError.new("private")
    calls = []
    faulty = lambda do |event|
      events << event
      raise "observer failed"
    end
    plan = contracts.compile do
      input :amount, Integer
      compute :quote, returns: Integer do |amount:|
        calls << amount
        raise failure if amount.zero?

        amount
      end
      output :quote, Integer
    end
    expect(contracts.execute(plan, inputs: { amount: 1 }, observer: faulty).output(:quote)).to eq(1)
    expect { contracts.execute(plan, inputs: { amount: 0 }, observer: faulty) }.to raise_error(KeyError) do |error|
      expect(error).to equal(failure)
    end
    expect(events.last).to include(node: :quote, status: :failed, failure: :execution)
    expect(JSON.generate(events)).not_to include("private")
    expect(calls).to eq([1, 0])
  end

  it "keeps listeners per invocation, including updates, and rejects invalid observers before work" do
    calls = []
    service = Class.new(Igniter::Contract) do
      define do
        input :observer, Integer
        compute :copy, returns: Integer do |observer:|
          calls << observer
          observer
        end
        output :copy, Integer
      end
    end
    expect { service.execute({ observer: 0 }, observer: false) }.to raise_error(ArgumentError, /observer/)
    run = service.call({ observer: 1 }, observer: observer)
    expect(run.inputs).to eq(observer: 1)
    run.update_inputs({ observer: 2 })
    expect(events.size).to eq(6)
    other = []
    run.update_inputs({ observer: 3 }, observer: other.method(:<<))
    expect(other).to eq(events)
    expect(run.output(:copy)).to eq(3)
    expect(calls).to eq([1, 2, 3])
  end
end
