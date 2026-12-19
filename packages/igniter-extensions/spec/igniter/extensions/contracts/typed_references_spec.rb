# frozen_string_literal: true

require "json"
require_relative "../../../spec_helper"

module BookingReferences
  class ServiceId < Igniter::Scalar
    base Symbol
  end

  Services = Igniter::List[ServiceId]

  class Criteria < Igniter::Record
    field :services, Services
    field :zip, String
  end

  class Request < Igniter::Record
    field :criteria, Criteria
    field :path, Services
    field :optional, Igniter::Option[Criteria]
  end

  class Coverage < Igniter::Variant
    case_of :covered, "Available.", services: Services
    case_of :outside, "Unavailable."
  end

  class Search < Igniter::Source
    fact :criteria, Criteria
    fact :services, Services
  end

  class Pricing < Igniter::Contract
    define do
      input :services, Services
      compute :price, returns: Integer do |services:|
        5000 + services.sum { |id| { washer: 3000, dryer: 2000 }.fetch(id) }
      end
      output :price, Integer
    end
  end

  RSpec.describe "Typed references and record projections" do
    let(:env) { Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack) }
    let(:raw) { %i[dryer washer dryer] }

    it "type checks both a fact and a field of a fact at the child input, preserving the author's path" do
      environment = Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack,
                                            Igniter::Contracts::FlowControlPack, Igniter::Contracts::SourcePack)
      compile = lambda do |path|
        environment.compile do
          search = input :search, Search
          selected = path.reduce(search) { |ref, key| ref[key] }
          compute(:quote, Pricing, services: selected)
          output :result, Coverage do
            finish(:outside) { |quote:| quote > 9000 }
            finish :covered, inputs: { services: selected }
          end
        end
      end

      [[:services], %i[criteria services]].each do |path|
        graph = compile.call(path)
        expect(graph.describe.dig(:bindings, :quote, :inputs)).to eq(services: [:search, *path])
        provider = double
        value = path.first == :criteria ? { services: [:washer], zip: "10001" } : [:washer]
        expect(provider).to receive(path.first).once.and_return(value)
        run = environment.execute(graph, inputs: { search: Search.bind(provider) })
        expect(run.state.fetch(:quote)).to eq(8000)
        expect(run.output(:result).services).to eq([:washer])
      end
      expect { compile.call(%i[criteria zip]) }
        .to raise_error(Igniter::Contracts::ValidationError, /compose :quote search\.criteria\.zip: String -> services:/)
    end

    it "charges for normalized services, not the identically typed raw list" do
      calls = 0
      graph = env.compile do
        input :services, Services
        criteria = compute :criteria, returns: Criteria do |services:|
          calls += 1
          { services: services.uniq, zip: "10001" }
        end
        compute(:quote, Pricing, services: criteria.services)
        output :quote, Integer
      end
      expect(graph.operations.map(&:name)).to eq(%i[services criteria quote quote])
      expect(graph.operations.fetch(2).attribute(:depends_on)).to eq([:criteria])
      expect(graph.describe.dig(:bindings, :quote, :inputs)).to eq(services: %i[criteria services])
      expect(calls).to be_zero

      run = env.execute(graph, inputs: { services: raw })
      expect(run.output(:quote)).to eq(10_000)
      expect(Pricing.call(services: raw).result.price).to eq(12_000)
      expect(run.explain[:steps].map { |step| step[:node] }).to eq(%i[criteria quote])
      expect(run.explain.dig(:steps, 1, :child, :ports, :inputs)).to eq(services: :reused)
      expect(calls).to eq(1)
    end

    it "normalizes local, explicit and bracket paths to the same plan, including nested fields" do
      plans = %i[local explicit mixed].map do |form|
        env.compile do
          request = input :booking, Request
          selected = case form
                     when :local then request.criteria.services
                     when :explicit then port(:booking)[:criteria][:services]
                     when :mixed then port(:booking).criteria[:services]
                     end
          compute(:quote, Pricing[:price], services: selected)
          output :quote, Integer
        end
      end
      expect(plans.map(&:describe).uniq.size).to eq(1)
      plan = plans.first.describe
      path = plan.dig(:bindings, :quote, :inputs, :services)
      expect(path).to eq(%i[booking criteria services])
      expect(path).to be_frozen
      expect(JSON.parse(JSON.generate(plan)).dig("bindings", "quote", "inputs", "services")).to eq(%w[booking criteria services])
      booking = { criteria: { services: [:washer], zip: "10001" }, path: [:dryer], optional: nil }
      plans.each { |graph| expect(env.execute(graph, inputs: { booking: booking }).output(:quote)).to eq(8000) }
    end

    it "forwards a whole local port, then projects a child output without invoking a record reader" do
      record = Class.new(Igniter::Record) do
        field :services, Services

        def services
          raise "must not call the product reader"
        end
      end
      child = Class.new(Igniter::Contract) do
        define do
          input :services, Services
          compute(:criteria, returns: record) { |services:| { services: services } }
          output :criteria, record
        end
      end
      run = env.run(inputs: { raw: [:dryer] }) do
        services = input :raw, Services
        criteria = compute(:selected, child, services:)
        compute(:quote, Pricing, services: criteria.services)
        output :quote, Integer
      end
      expect(run.output(:quote)).to eq(7000)
      expect(run.compiled_graph.describe.dig(:bindings, :selected, :inputs)).to eq(services: :raw)
      expect(run.compiled_graph.describe.dig(:bindings, :quote, :inputs)).to eq(services: %i[selected services])
    end

    it "reuses the exact admitted collection without checking elements again" do
      checks = []
      service = Class.new(Igniter::Scalar) do
        base Symbol
        must(:accepted) { |id| checks << id }
      end
      list = Igniter::List[service]
      record = Class.new(Igniter::Record) { field :services, list }
      child = Class.new(Igniter::Contract) do
        define do
          input :items, list
          output :items, list
        end
      end
      run = env.run(inputs: { criteria: { services: raw } }) do
        criteria = input :criteria, record
        compose :selected, contract: child, inputs: { items: criteria.services }
        output :selected, list
      end
      expect(run.output(:selected)).to equal(run.state.fetch(:criteria).services)
      expect(checks).to eq(raw)
    end

    it "requires the declared collection on a projected child edge and checks it only at the producer" do
      checks = []
      normalized = Class.new(Igniter::Collection) do
        base Services
        must(:sorted_unique) do |values|
          checks << values
          values.each_cons(2).all? { |a, b| a < b }
        end
      end
      selection = Class.new(Igniter::Record) { field :services, normalized }
      consumer = Class.new(Igniter::Contract) do
        define do
          input :services, normalized
          output :services, normalized
        end
      end

      report = env.compilation_report do
        raw = input :raw, Criteria
        compute(:selected, consumer, services: raw.services)
        output :selected, normalized
      end
      expect(report.findings.map(&:code)).to eq([:port_type_mismatch])
      expect(report.findings.first.metadata).to include(source: %i[raw services], target: :services)

      plan = env.compile do
        input :raw, Services
        criteria = compute(:criteria, returns: selection) { |raw:| { services: raw.uniq.sort } }
        compute(:selected, consumer, services: criteria.services)
        compute(:quote, Pricing, services: :selected)
        output :quote, Integer
      end
      plan.describe
      expect(checks).to be_empty
      run = env.execute(plan, inputs: { raw: raw })
      expect(run.output(:quote)).to eq(10_000)
      expect(run.state.fetch(:selected)).to equal(run.state.fetch(:criteria).services)
      2.times { run.explain }
      expect(checks).to eq([%i[dryer washer]])
    end

    it "lets keyword parameters shadow definition locals and rejects leaked references as values" do
      run = env.run(inputs: { criteria: { services: raw, zip: "10001" } }) do
        criteria = input :criteria, Criteria
        compute(:count, returns: Integer) { |criteria:| criteria.services.size }
        compute(:quote, Pricing, services: criteria.services)
        output :count, Integer
      end
      expect(run.output(:count)).to eq(3)

      expect do
        env.run(inputs: { criteria: { services: raw, zip: "10001" } }) do
          ref = input :criteria, Criteria
          compute(:leak, returns: Services) { ref.services }
          output :leak, Services
        end
      end.to raise_error(Igniter::Types::AdmissionError, /wrong_type/)
    end

    it "supports bracket access for a colliding field, an optional leaf and a shared root" do
      child = Class.new(Igniter::Contract) do
        define do
          input :selected, Services
          input :maybe, Igniter::Option[Criteria]
          output :selected, Services
          output :maybe, Igniter::Option[Criteria]
        end
      end
      data = { criteria: { services: [:washer], zip: "10001" }, path: [:dryer], optional: nil }
      graph = env.compile do
        booking = input :booking, Request
        compute(:items, child[:selected], selected: booking[:path], maybe: booking.optional)
        output :items, Services
      end
      expect(graph.operations.fetch(1).attribute(:depends_on)).to eq([:booking])
      expect(env.execute(graph, inputs: { booking: data }).output(:items)).to eq([:dryer])
    end

    it "keeps a copied path immutable after its source type has been checked" do
      selected = nil
      graph = env.compile do
        criteria = input :criteria, Criteria
        selected = criteria.services.dup
        compute(:price, Pricing, services: selected)
        output :price, Integer
      end
      expect { selected.instance_variable_set(:@path, %i[criteria zip]) }.to raise_error(FrozenError)
      expect { selected.path.replace(%i[criteria zip]) }.to raise_error(FrozenError)
      expect(graph.describe.dig(:bindings, :price, :inputs, :services)).to eq(%i[criteria services])
    end

    it "does not let output metadata assert a projection the runtime would not perform" do
      expect do
        env.compile do
          input :criteria, Criteria
          output :criteria, Services, projections: { criteria: %i[criteria services] }
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /criteria/)
    end

    it "reports the declared source field, destination and nominal mismatch" do
      report = env.compilation_report do
        criteria = input :criteria, Criteria
        compute(:price, Pricing, services: criteria.zip)
        output :price, Integer
      end
      expect(report.compiled_graph).to be_nil
      issue = report.findings.fetch(0)
      expect(issue.code).to eq(:port_type_mismatch)
      expect(issue.metadata).to include(source: %i[criteria zip], target: :services, actual: "String", expected: Services.name)
      expect(issue.message).to include("criteria.zip", "price", "services")
    end

    it "refuses unknown fields, methods, non-record traversal and variant payloads before executing" do
      calls = []
      [[:typo], %i[criteria typo], %i[criteria services first], %i[criteria zip size],
       %i[optional services], [:to_h]].each do |path|
        report = env.compilation_report do
          request = compute(:request, returns: Request) { calls << :producer }
          selected = path.reduce(request) { |ref, key| ref[key] }
          compute(:price, Pricing, services: selected)
          output :price, Integer
        end
        expect(report.compiled_graph).to be_nil
        expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
        expect(report.findings.first.metadata[:source]).to eq([:request, *path])
      end
      expect do
        env.compile do
          coverage = input :coverage, Coverage
          compute(:price, Pricing, services: coverage.services)
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /coverage.services/)
      expect(calls).to be_empty
    end

    it "refuses both foreign root and field references, even with identical declarations" do
      foreign = nil
      env.compile do
        foreign = input :criteria, Criteria
        output :criteria, Criteria
      end
      expect([foreign, foreign.path, foreign.services, foreign.services.path]).to all(be_frozen)
      expect(foreign.path).to eq([:criteria])
      report = env.compilation_report do
        input :criteria, Criteria
        compute(:quote, Pricing, services: foreign.services)
      end
      expect(report.findings.map(&:code)).to eq([:foreign_port_reference])
      expect(report.compiled_graph).to be_nil

      consumer = Class.new(Igniter::Contract) do
        define do
          input :record, Criteria
          output :record, Criteria
        end
      end
      expect do
        env.compile do
          input :criteria, Criteria
          compute(:selected, consumer, record: foreign)
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /another graph/)
    end

    it "keeps unknown roots, forward references, cycles and literal arrays out of plans" do
      unknown = env.validation_report { compute(:price, Pricing, services: port(:absent).services) }
      expect(unknown.findings.map(&:code)).to include(:missing_compose_dependencies)
      forward = env.validation_report do
        compute(:price, Pricing, services: port(:criteria).services)
        input :criteria, Criteria
      end
      expect(forward.findings.map(&:code)).to include(:forward_reference)
      cycle = env.validation_report do
        compute(:price, Pricing, services: port(:criteria).services)
        compute(:criteria, returns: Criteria) { |price:| price }
      end
      expect(cycle.findings.map(&:code)).to include(:dependency_cycle)
      literal = env.validation_report do
        input :criteria, Criteria
        compute(:price, Pricing, services: %i[criteria services])
      end
      expect(literal.findings.map(&:code)).to eq([:invalid_port_binding])
    end

    it "never passes a reference as an untyped literal or silently indexes a list" do
      expect do
        env.compile do
          input :criteria
          compose :copy, inputs: { value: port(:criteria).services } do
            input :value
            output :value
          end
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /typed child/)
      expect { env.compile { port(:criteria).services[0] } }.to raise_error(ArgumentError, /symbol/)
    end

    it "does not schedule a projection or its child after an early return" do
      environment = Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack)
      run = environment.run(inputs: {}) do
        finish(:empty) { { price: 0 } }
        selection = compute(:criteria, returns: Criteria) { raise "not reached" }
        compute(:price, Pricing, services: selection.services)
        output :price, Integer
      end
      expect(run.output(:price)).to eq(0)
      expect(run.explain[:skipped]).to eq(%i[criteria price])
      expect(run.explain[:steps].map { |step| step[:node] }).to eq([:empty])
    end
  end
end
