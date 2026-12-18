# frozen_string_literal: true

require_relative "../../../spec_helper"

module BookingOutcomes
  Providers = Igniter::NonEmptyList[Symbol]
  Slots = Igniter::List[Integer]

  class CoverageResult < Igniter::Variant
    case_of :outside_service_area, "No local provider."
    case_of :select_services, "Select a service."
    case_of :no_common_provider, "No single provider."
    case_of :covered, "Coverage found.", providers: Providers
    group :not_covered, %i[outside_service_area select_services no_common_provider]
  end

  class SearchResult < Igniter::Variant
    cases_from CoverageResult, only: :not_covered
    case_of :no_availability, "No available visits."
    case_of :offers_ready, "Select a visit.", offers: Igniter::NonEmptyList[Integer]
  end

  class Coverage < Igniter::Contract
    define do
      input :zip, String
      input :services, Igniter::List[Symbol]
      compute :coverage, returns: CoverageResult do |zip:, services:|
        if zip == "99999"
          { tag: :outside_service_area }
        elsif services.empty?
          { tag: :select_services }
        elsif services.include?(:oven)
          { tag: :no_common_provider }
        else
          provider = { "10002" => :busy, "10004" => :unskilled }.fetch(zip, :north)
          { tag: :covered, providers: [provider] }
        end
      end
      output :coverage, CoverageResult
    end
  end

  class Availability < Igniter::Contract
    define do
      input :providers, Providers
      rule :slots, "Count free starts.", observe: :count
      compute :slots, returns: Slots,
                      rejects: { already_busy: "Already booked.", missing_skill: "Not qualified." } do |providers:, evidence:|
        providers.flat_map do |provider|
          next [10, 12] if provider == :north

          evidence.reject(provider == :busy ? :already_busy : :missing_skill)
          []
        end
      end
      output :slots, Slots
    end
  end

  class AvailabilityResult < Igniter::Variant
    case_of :no_availability, "No visits."
    case_of :available, "Visits.", slots: Igniter::NonEmptyList[Integer]
  end

  class FindVisits < Igniter::Contract
    self.profile = Igniter::Contracts.build_profile(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack)

    define do
      input :providers, Providers
      compute(:slots, Availability, providers: :providers)
      output :availability, AvailabilityResult do
        finish(:no_availability) { |slots:| slots.empty? }
        finish :available, inputs: [:slots]
      end
    end
  end

  RSpec.describe "Typed outcomes and narrowing" do
    let(:env) { Igniter::Contracts.with(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack) }
    let(:calls) { [] }
    let(:search) do
      log = calls
      env.compile do
        input :zip, String
        input :services, Igniter::List[Symbol]
        coverage = compute(:coverage, Coverage, zip: :zip, services: :services)
        providers = coverage.providers
        finish :not_covered, coverage.in.not_covered

        compute(:slots, Availability, providers:)
        finish :no_slots, outcome: :no_availability do |slots:|
          log << :guard
          slots.empty?
        end
        compute :offers, returns: Slots do |slots:|
          log << :pricing
          slots.map { |hour| hour * 100 }
        end
        finish :offers_ready, inputs: %i[offers]
        output :result, SearchResult
      end
    end

    it "describes the closed case table without a second outcome declaration" do
      info = search.describe
      expect(info.fetch(:outcomes).fetch(:result).keys).to eq(SearchResult.variants.keys)
      expect(info.dig(:outcomes, :result, :select_services)).to eq(description: "Select a service.", via: :not_covered)
      route = info.dig(:routes, :not_covered)
      expect(route).to eq(from: :coverage, group: :not_covered, cases: CoverageResult.groups.fetch(:not_covered), remaining: [:covered])
      expect(route[:cases]).to be_frozen
      expect(info.dig(:types, CoverageResult.name, :groups, :not_covered)).to eq(route[:cases])
      expect(info.dig(:routes, :no_slots)).to include(guard: [:slots], outcome: :no_availability)
      expect(info.dig(:routes, :offers_ready)).to include(inputs: { offers: :offers })
      expect(info.dig(:bindings, :slots, :inputs, :providers)).to eq(%i[coverage providers])
      expect(calls).to be_empty
    end

    it "distinguishes a local guard from a forwarded case in a group" do
      answer = Class.new(Igniter::Variant) do
        cases_from CoverageResult, only: :not_covered
        case_of :ready, "Ready."
      end
      graph = env.compile do
        input :services, Igniter::List[Symbol]
        coverage = input :coverage, CoverageResult
        output :result, answer do
          finish(:empty_request, outcome: :select_services) { |services:| services.empty? }
          finish :not_covered, coverage.in.not_covered
          finish :ready
        end
      end
      expect(graph.describe.dig(:outcomes, :result, :select_services, :via)).to eq(%i[empty_request not_covered])
      expect(graph.describe.dig(:outcomes, :result, :outside_service_area, :via)).to eq(:not_covered)
      { [] => :empty_request, [:washer] => :not_covered }.each do |services, winner|
        run = env.execute(graph, inputs: { services:, coverage: { tag: :select_services } })
        expect(run.explain.dig(:outcomes, :result)).to include(code: :select_services, via: winner)
      end
    end

    it "prices only quotes and successful bookings, once, independently of availability" do
      log = calls
      answer = Class.new(Igniter::Variant) do
        cases_from CoverageResult, only: :not_covered
        case_of :quote_ready, "Just the quote.", prices: Integer
        cases_from AvailabilityResult, only: :no_availability
        case_of :offers_ready, "Visits with quotes.", offers: Slots
      end
      pricing = Class.new(Igniter::Contract) do
        define do
          input :providers, Providers
          compute :fee, returns: Integer do |providers:|
            log << :pricing
            providers.size * 100
          end
          output :fee, Integer
        end
      end
      graph = env.compile do
        input :mode, Symbol
        input :zip, String
        input :services, Igniter::List[Symbol]
        criteria = compute(:criteria, returns: Igniter::List[Symbol]) { |services:| services.uniq }
        coverage = compute(:coverage, Coverage, zip: :zip, services: criteria)
        availability = compute(:availability, FindVisits, providers: coverage.providers)
        compute(:prices, pricing, providers: coverage.providers)
        compute :offers, returns: Slots, inputs: { slots: availability.slots, prices: :prices } do |slots:, prices:|
          slots.map { |hour| hour * prices }
        end
        output :result, answer do
          finish :not_covered, coverage.in.not_covered
          finish(:quote_ready, inputs: [:prices]) { |mode:| mode == :quote }
          finish :no_slots, availability.is.no_availability
          finish :offers_ready, inputs: [:offers]
        end
      end

      expected = [
        { finish: :not_covered, prepare: %i[criteria coverage], materialize: [] },
        { finish: :quote_ready, prepare: [], materialize: [:prices] },
        { finish: :no_slots, prepare: [:availability], materialize: [] },
        { finish: :offers_ready, prepare: [], materialize: %i[prices offers] }
      ]
      expect(graph.describe.dig(:execution_plan, :segments)).to eq(expected)
      _, quote, _, full = graph.execution_plan.segments
      expect(quote.materialize.first).to equal(full.materialize.first)
      expect(quote.materialize.first.kind).to eq(:compose)

      miss = env.execute(graph, inputs: { zip: "99999", services: [], mode: :quote })
      expect(miss.output(:result).tag).to eq(:outside_service_area)
      expect(miss.state.keys & %i[availability prices offers]).to be_empty
      expect(calls).to be_empty

      report = env.execution_report(graph, inputs: { zip: "10002", services: [:washer], mode: :full })
      expect(report.explain[:finished_by]).to eq(:no_slots)
      expect(report.explain[:skipped]).to contain_exactly(:prices, :offers, :offers_ready)
      expect(report.explain.dig(:ports, :nodes)).not_to have_key(:prices)
      expect(report.trace.map { |event| event[:path].first } & %i[prices offers]).to be_empty
      pricing_rows = report.plan.select { |row| row[:path].first == :prices }
      expect(pricing_rows.map { |row| row[:status] }).to eq([:skipped] * 4)
      expect(report.plan.last[:status]).to eq(:via_finish)
      expect(calls).to be_empty

      quoted = env.execute(graph, inputs: { zip: "10002", services: [:washer], mode: :quote })
      expect(quoted.output(:result).prices).to eq(100)
      expect(quoted.state.key?(:availability)).to be(false)
      expect(quoted.explain[:steps].map { |step| step[:node] }).to eq(%i[criteria coverage not_covered prices quote_ready])
      expect(calls).to eq([:pricing])

      success = env.execute(graph, inputs: { zip: "10001", services: [:washer], mode: :full })
      expect(success.output(:result).offers).to eq([1000, 1200])
      expect(success.explain[:steps].map { |step| step[:node] }).to eq(
        %i[criteria coverage not_covered quote_ready availability no_slots prices offers offers_ready]
      )
      expect(calls).to eq(%i[pricing pricing])
    end

    it "rejects checking availability before coverage and identifies the transitive demand" do
      answer = Class.new(Igniter::Variant) do
        cases_from CoverageResult, only: :not_covered
        cases_from AvailabilityResult, only: :no_availability
        case_of :ready, "Visits.", slots: Igniter::NonEmptyList[Integer]
      end
      report = env.compilation_report do
        coverage = input :coverage, CoverageResult
        compute(:eligible, returns: Providers, inputs: { list: coverage.providers }) { |list:| list }
        availability = compute(:availability, FindVisits, providers: :eligible)
        output :answer, answer do
          finish :no_slots, availability.is.no_availability
          finish :not_covered, coverage.in.not_covered
          finish :ready, inputs: { slots: availability.slots }
        end
      end
      expect(report.compiled_graph).to be_nil
      expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      error = report.findings.first
      expect(error.subjects).to eq([:eligible])
      expect(error.message).to include("coverage.providers", "no_slots", "prepare", "outside_service_area")
      expect(error.metadata).to include(finish: :no_slots, phase: :prepare, remaining: CoverageResult.variants.keys)
    end

    it "checks both the actual field and its destination type after proving the path" do
      [%i[providers port_type_mismatch], %i[unknown invalid_port_projection]].each do |field, expected|
        report = env.compilation_report do
          coverage = input :coverage, CoverageResult
          input :services, Igniter::List[Symbol]
          input :slots, Slots
          compute(:check, Coverage, zip: coverage[field], services: :services)
          output :answer, SearchResult do
            finish :miss, coverage.in.not_covered
            finish(:no_availability) { |check:| check.tag != :covered }
            finish :offers_ready, inputs: { offers: :slots }
          end
        end
        expect(report.findings.map(&:code)).to eq([expected])
      end
    end

    it "keeps the linear schedule when an otherwise unused child contains an effect" do
      log = calls
      kernel = Igniter::Contracts.build_kernel(Igniter::Extensions::Contracts::ComposePack, Igniter::Contracts::FlowControlPack)
      kernel.effects.register(:notify, ->(invocation:) { log << invocation.payload })
      profile = kernel.finalize
      graph = Igniter::Contracts.compile(profile: profile) do
        input :n, Integer
        compose :child, inputs: [:n] do
          input :n, Integer
          effect(:send, using: :notify, depends_on: :n) { |n:| n }
          output :n, Integer
        end
        output :answer, Class.new(Igniter::Variant) { case_of :ok, "Done." } do
          finish :ok
        end
      end
      expect(graph.execution_plan).to be_nil
      expect(graph.describe).not_to have_key(:execution_plan)
      expect(calls).to be_empty
      result = Igniter::Contracts.execute(graph, profile: profile, inputs: { n: 12 })
      expect(result.explain[:steps].map { |step| step[:node] }).to eq(%i[child ok])
      expect(calls).to eq([12])
    end

    it "forwards shared misses as new public cases and never reads providers on those paths" do
      [["99999", [], :outside_service_area], ["10001", [], :select_services],
       ["10001", %i[washer oven], :no_common_provider]].each do |zip, services, tag|
        run = env.execute(search, inputs: { zip: zip, services: services })
        expect(run.state.fetch(:coverage)).to be_a(CoverageResult)
        expect(run.output(:result)).to be_a(SearchResult)
        expect(run.output(:result).tag).to eq(tag)
        expect(run.finished_by).to eq(:not_covered)
        expect(run.explain[:skipped]).to eq(%i[slots no_slots offers offers_ready])
        expect(run.explain.dig(:outcomes, :result)).to eq(
          status: :matched, code: tag, description: CoverageResult.variants.fetch(tag).description, via: :not_covered
        )
        expect(run.explain[:steps].map { |step| step[:node] }).to eq(%i[coverage not_covered])
      end
      expect(calls).to be_empty
    end

    it "distinguishes two reasons for the same guarded miss and never speculates on pricing" do
      { "10002" => :already_busy, "10004" => :missing_skill }.each do |zip, reason|
        run = env.execute(search, inputs: { zip: zip, services: [:washer] })
        expect(run.finished_by).to eq(:no_slots)
        expect(run.output(:result).tag).to eq(:no_availability)
        expect(run.explain[:skipped]).to eq(%i[offers offers_ready])
        detail = run.explain[:steps].find { |step| step[:node] == :slots }.fetch(:child)
        step = detail[:steps].first
        expect(step).to include(count: 0)
        expect(step.fetch(:rejections).keys).to eq([reason])
        expect(step.dig(:rejections, reason, :count)).to eq(1)
      end
      expect(calls).to eq(%i[guard guard])
    end

    it "finishes with admitted offers once and keeps explanations separate from payloads" do
      run = env.execute(search, inputs: { zip: "10001", services: [:washer] })
      expect(run.output(:result).offers).to equal(run.state.fetch(:offers))
      expect(run.output(:result).offers).to eq([1000, 1200])
      expect(run.finished_by).to eq(:offers_ready)
      2.times do
        expect(run.explain.dig(:outcomes, :result, :code)).to eq(:offers_ready)
        expect(run.explain[:steps].map { |step| step[:status] }).to eq(%i[done pass done pass done return])
        expect(run.explain.to_s).not_to match(/1000|1200|north/)
      end
      expect(calls).to eq(%i[guard pricing])
    end

    it "allows only a preceding structural exit to narrow this particular producer" do
      %i[before sibling opaque].each do |reason|
        report = env.compilation_report do
          original = input :coverage, CoverageResult
          sibling = input :other, CoverageResult
          finish(:opaque, outcome: :no_availability) { |coverage:| coverage.tag != :covered } if reason == :opaque
          compute(:early, Availability, providers: original.providers) unless reason == :sibling
          finish :not_covered, original.in.not_covered
          compute(:slots, Availability, providers: reason == :sibling ? sibling.providers : original.providers)
          finish(:no_slots, outcome: :no_availability) { |slots:| slots.empty? } unless reason == :opaque
          finish :offers_ready, inputs: { offers: :slots }
          output :result, SearchResult
        end
        expect(report.compiled_graph).to be_nil
        expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      end
    end

    it "removes explicit sets in order and exposes the payload only on the last remaining case" do
      define_graph = lambda do |early|
        env.compilation_report do
          coverage = input :coverage, CoverageResult
          finish :no_match, coverage.in(:outside_service_area, :no_common_provider)
          compute(:early, Availability, providers: coverage.providers) if early
          finish :needs_input, coverage.is.select_services
          compute(:slots, Availability, providers: coverage.providers)
          finish(:no_availability) { |slots:| slots.empty? }
          finish :offers_ready, inputs: { offers: :slots }
          output :result, SearchResult
        end
      end
      invalid = define_graph.call(true)
      expect(invalid.findings.map(&:code)).to eq([:invalid_port_projection])
      expect(invalid.findings.first.subjects).to eq([:early])
      plan = define_graph.call(false).to_compiled_graph
      routes = plan.describe.fetch(:routes)
      expect(routes[:no_match]).to eq(from: :coverage, cases: %i[outside_service_area no_common_provider],
                                      remaining: %i[select_services covered])
      expect(routes[:needs_input]).to eq(from: :coverage, cases: [:select_services], remaining: [:covered])
      expect(routes[:no_match][:remaining]).to be_frozen
      { outside_service_area: :no_match, no_common_provider: :no_match, select_services: :needs_input }.each do |tag, via|
        run = env.execute(plan, inputs: { coverage: { tag: tag } })
        expect(run.finished_by).to eq(via)
        expect(run.output(:result).tag).to eq(tag)
        expect(run.state.key?(:slots)).to be(false)
      end
      run = env.execute(plan, inputs: { coverage: { tag: :covered, providers: [:north] } })
      expect(run.output(:result).offers).to eq([10, 12])
    end

    it "forwards a checked projection to a terminal payload and preserves the exact field type" do
      result_type = Class.new(Igniter::Variant) do
        cases_from CoverageResult, only: %i[outside_service_area select_services no_common_provider]
        case_of :ready, "Ready.", companies: Providers
      end
      run = env.run(inputs: { coverage: { tag: :covered, providers: [:north] } }) do
        input :coverage, CoverageResult
        finish :stop, port(:coverage).in.not_covered
        finish :ready, inputs: { companies: port(:coverage)[:providers] }
        output :result, result_type
      end
      expect(run.output(:result).companies).to equal(run.state.fetch(:coverage).providers)
      expect(run.compiled_graph.describe.dig(:routes, :ready, :inputs, :companies)).to eq(%i[coverage providers])
    end

    it "does not reinterpret an invalid covered payload as a miss" do
      bad = Class.new(Igniter::Contract) do
        define do
          compute(:coverage, returns: CoverageResult) { { tag: :covered, providers: [] } }
          output :coverage, CoverageResult
        end
      end
      graph = env.compile do
        coverage = compute(:source, bad)
        finish :missed, coverage.in.not_covered
        compute(:slots, Availability, providers: coverage.providers)
        finish(:no_slots, outcome: :no_availability) { |slots:| slots.empty? }
        finish :offers_ready, inputs: { offers: :slots }
        output :result, SearchResult
      end
      expect { env.execute(graph, inputs: {}) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.code).to eq(:empty_list)
        expect(error.violation.path).to eq(%i[source coverage covered providers])
      end
    end

    it "rejects lookalike tags, ambiguous or empty remainders, unknown selectors and a second narrowing" do
      lookalike = Class.new(Igniter::Variant) do
        case_of :outside_service_area, "Different meaning."
        case_of :covered, "Found."
      end
      changed = Class.new(Igniter::Variant) do
        cases_from CoverageResult, only: :not_covered
        case_of :paused, "Temporarily paused."
        case_of :covered, "Covered.", providers: Providers
        group :not_covered, CoverageResult.groups.fetch(:not_covered)
      end
      single = Class.new(Igniter::Variant) { case_of :only, "Only." }
      [[lookalike, :outside_service_area, /outside_service_area.*imported/], [changed, :not_covered, /exactly one.*paused/],
       [CoverageResult, :unknown, /unknown case :unknown/], [String, :covered, /variant/],
       [single, :only, /exactly one.*none/], [CoverageResult, :covered, /covered.*without payload/]].each do |type, selector, error|
        expect do
          env.compile do
            source = input :source, type
            finish :stop, selector == :not_covered ? source.in.not_covered : source.is[selector]
            finish :no_availability
            output :result, SearchResult
          end
        end.to raise_error(Igniter::Contracts::ValidationError, error)
      end
      expect do
        env.compile do
          coverage = input :coverage, CoverageResult
          finish :first, coverage.in.not_covered
          finish :second, coverage.in.not_covered
          finish :no_availability
          output :result, SearchResult
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /already narrowed/)
    end

    it "checks selectors against their own namespace and rejects overlapping exits" do
      {
        /unknown case :not_covered/ => ->(c) { finish :bad, c.is.not_covered },
        /unknown group :covered/ => ->(c) { finish :bad, c.in.covered },
        /unknown case :missing/ => ->(c) { finish :bad, c.in(:outside_service_area, :missing) },
        /select_services already forwarded/ => lambda do |c|
          finish :first, c.is.select_services
          finish :overlap, c.in.not_covered
        end
      }.each do |message, declare|
        report = env.compilation_report do
          coverage = input :coverage, CoverageResult
          instance_exec(coverage, &declare)
          finish :no_availability
          output :result, SearchResult
        end
        expect(report.compiled_graph).to be_nil
        expect(report.findings.first.message).to match(message)
      end
    end

    it "rejects malformed selectors, mixed exits and positional projections" do
      [
        ->(c) { finish :bad, c.not_covered },
        ->(c) { finish :bad, c.not.covered },
        ->(c) { finish :bad, c.providers.is.ready },
        ->(c) { finish :bad, c.providers.in(:left, :right) },
        ->(c) { finish :bad, c.in },
        ->(c) { finish :bad, c.in(:covered) },
        ->(c) { finish :bad, c.in(:a, "b") },
        ->(c) { finish :bad, c.in(:a, :a) },
        ->(c) { finish :bad, c.in.not_covered, outcome: :outside_service_area },
        ->(c) { finish(:bad, c.in.not_covered) { true } },
        ->(c) { finish :bad, c.in.not_covered, nil }
      ].each do |declare|
        expect { env.compile { instance_exec(input(:coverage, CoverageResult), &declare) } }.to raise_error(ArgumentError)
      end
    end

    it "rejects foreign selectors and reports duplicate names before execution" do
      foreign = nil
      env.compile { foreign = input :coverage, CoverageResult }
      [foreign.in.not_covered, foreign.is.select_services, foreign.in(:outside_service_area, :no_common_provider)].each do |selector|
        report = env.compilation_report do
          input :coverage, CoverageResult
          finish :stop, selector
          finish :no_availability
          output :result, SearchResult
        end
        expect(report.findings.map(&:code)).to include(:foreign_port_reference)
      end
      report = env.compilation_report do
        coverage = input :coverage, CoverageResult
        finish :stop, coverage.in.not_covered
        finish :stop, outcome: :no_availability
        output :result, SearchResult
      end
      expect(report.findings.map(&:code)).to include(:duplicate_node_names)
    end

    it "requires an import from the actual producer even when two variants share the same case object" do
      common = Class.new(Igniter::Variant) { case_of :miss, "Missing." }
      coverage = Class.new(Igniter::Variant) do
        cases_from common, only: [:miss]
        case_of :covered, "Covered."
      end
      answer = Class.new(Igniter::Variant) do
        cases_from common, only: [:miss]
        case_of :ready, "Ready."
      end
      expect(coverage.variants[:miss]).to equal(answer.variants[:miss])
      expect do
        env.compile do
          input :coverage, coverage
          finish :missed, port(:coverage).is.miss
          finish :ready
          output :result, answer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /must be imported/)
    end

    it "rejects invalid routes before calling a guard or producer" do
      log = calls
      malformed = {
        missing: -> { finish(:no_availability, outcome: :no_availability) { log << :guard } },
        unknown: -> { finish :bad, outcome: :typo },
        incomplete: lambda do
          finish(:a, outcome: :no_availability) { true }
          finish :no_availability
        end,
        duplicate_name: lambda do
          finish(:no_availability) { true }
          finish :no_availability
        end,
        extra: -> { finish :no_availability, inputs: [:offers] },
        missing_payload: -> { finish :offers_ready },
        after: lambda do
          finish :no_availability
          compute(:late, returns: Integer) { 42 }
        end,
        mixed: lambda do
          finish(:raw, depends_on: :offers) { nil }
          finish :no_availability
        end
      }
      errors = { missing: /terminal/, unknown: /typo/, incomplete: /unrouted cases: .*offers_ready/,
                 duplicate_name: /duplicate node names: no_availability/, extra: /unexpected fields/,
                 missing_payload: /missing fields/, after: /cannot follow terminal/, mixed: /mix raw/ }
      malformed.each do |key, declare|
        expect do
          env.compile do
            compute(:offers, returns: Slots) { log << :producer }
            instance_exec(&declare)
            output :result, SearchResult
          end
        end.to raise_error(Igniter::Contracts::ValidationError, errors.fetch(key))
      end
      expect(log).to be_empty
    end
  end
end
