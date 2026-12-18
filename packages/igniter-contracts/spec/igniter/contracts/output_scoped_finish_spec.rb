# frozen_string_literal: true

require_relative "../../spec_helper"

module ScopedFinishes
  class Coverage < Igniter::Variant
    case_of :outside, "Outside coverage."
    case_of :unsupported, "Unsupported."
    case_of :covered, "Covered.", providers: Igniter::NonEmptyList[Symbol]
    group :misses, %i[outside unsupported]
  end

  class Answer < Igniter::Variant
    cases_from Coverage, only: :misses
    case_of :selected, "Matched.", providers: Igniter::NonEmptyList[Symbol]
  end

  RSpec.describe "Output-scoped finish" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::FlowControlPack) }

    it "lowers selectors and narrowed fields to the same routes, trace and result as flat exits" do
      scoped = env.compile do
        coverage = input :coverage, Coverage
        output :answer, Answer do
          finish :miss, coverage.in.misses
          finish :selected, inputs: { providers: port(:coverage).providers }
        end
      end
      flat = env.compile do
        coverage = input :coverage, Coverage
        finish :miss, coverage.in.misses
        finish :selected, inputs: { providers: coverage.providers }
        output :answer, Answer
      end

      expect(scoped.describe).to eq(flat.describe)
      [{ tag: :outside }, { tag: :unsupported }, { tag: :covered, providers: [:north] }].each do |value|
        trace = []
        reference_trace = []
        run = env.execute(scoped, inputs: { coverage: value }, observer: trace.method(:<<))
        expected = env.execute(flat, inputs: { coverage: value }, observer: reference_trace.method(:<<))
        expect(run.output(:answer)).to be_a(Answer)
        expect(run.output(:answer).to_h).to eq(expected.output(:answer).to_h)
        expect(run.finished_by).to eq(expected.finished_by)
        expect(run.explain).to eq(expected.explain)
        expect(trace).to eq(reference_trace)
      end
    end

    it "checks guards in priority order only at runtime, including a guarded payload" do
      calls = []
      graph = env.compile do
        input :area, Symbol
        input :providers, Igniter::List[Symbol]
        output :answer, Answer do
          finish :outside do |area:|
            calls << :outside
            area == :outside
          end
          finish :pick, outcome: :selected, inputs: [:providers] do |providers:|
            calls << :pick
            !providers.empty?
          end
          finish :unsupported
        end
      end

      expect(graph.describe.dig(:outcomes, :answer, :selected, :via)).to eq(:pick)
      expect(calls).to be_empty
      expect(env.execute(graph, inputs: { area: :outside, providers: [:north] }).finished_by).to eq(:outside)
      expect(calls).to eq([:outside])
      expect(env.execute(graph, inputs: { area: :local, providers: [:north] }).output(:answer).providers).to eq([:north])
      expect(env.execute(graph, inputs: { area: :local, providers: [] }).finished_by).to eq(:unsupported)
    end

    it "never falls through after selecting an invalid payload" do
      graph = env.compile do
        input :providers, Igniter::List[Symbol]
        output :answer, Answer do
          finish(:selected, inputs: [:providers]) { true }
          finish(:outside) { raise "unexpected fallback" }
          finish :unsupported
        end
      end
      expect { env.execute(graph, inputs: { providers: [] }) }.to raise_error(Igniter::Types::AdmissionError) do |error|
        expect(error.violation.path).to eq(%i[selected answer selected providers])
      end
    end

    it "keeps the profile gate and the single variant output requirement even for bare terminals" do
      choice = Class.new(Igniter::Variant) { case_of :ok, "Accepted." }
      expect do
        Igniter::Contracts.compile { output(:answer, choice) { finish :ok } }
      end.to raise_error(Igniter::Contracts::UnknownDslKeywordError, /finish/)
      expect do
        env.compile { output(:answer, String) { finish :ok } }
      end.to raise_error(Igniter::Contracts::ValidationError, /one variant output/)
      expect do
        env.compile do
          input :answer, choice
          output(:answer, choice) { finish :ok }
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /separate producer/)
    end

    it "reports invalid routes without running the guards" do
      report = env.compilation_report do
        output :answer, Answer do
          finish(:outside) { raise "ran a guard" }
          finish :selected
        end
      end
      expect(report.compiled_graph).to be_nil
      expect(report.findings.map(&:message)).to include(/unrouted cases: unsupported/, /missing fields: providers/)
    end

    it "reads an early declaration only on the path proving that its payload exists" do
      calls = []
      graph = env.compile do
        coverage = input :coverage, Coverage
        compute(:providers, returns: Igniter::List[Symbol], inputs: { list: coverage.providers }) do |list:|
          calls << list
          list
        end
        output :answer, Answer do
          finish :miss, coverage.in.misses
          finish :selected, inputs: [:providers]
        end
      end
      expect(calls).to be_empty
      miss = env.execute(graph, inputs: { coverage: { tag: :outside } })
      expect(miss.output(:answer).tag).to eq(:outside)
      expect(miss.explain[:skipped]).to eq(%i[providers selected])
      expect(calls).to be_empty
      hit = env.execute(graph, inputs: { coverage: { tag: :covered, providers: [:north] } })
      expect(hit.output(:answer).providers).to eq([:north])
      expect(calls).to eq([[:north]])
    end

    it "rejects a payload demanded before proof even if a later finish would be safe" do
      answer = Class.new(Igniter::Variant) do
        cases_from Coverage, only: :misses
        case_of :fallback, "Fallback.", providers: Igniter::NonEmptyList[Symbol]
        case_of :selected, "Selected.", providers: Igniter::NonEmptyList[Symbol]
      end
      report = env.compilation_report do
        coverage = input :coverage, Coverage
        compute(:providers, returns: Igniter::List[Symbol], inputs: { list: coverage.providers }) { |list:| list }
        output :answer, answer do
          finish(:fallback, outcome: :fallback, inputs: [:providers]) { false }
          finish :miss, coverage.in.misses
          finish :selected, inputs: [:providers]
        end
      end
      expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      expect(report.findings.first.metadata).to include(source: %i[coverage providers], finish: :fallback,
                                                        phase: :materialize, remaining: %i[outside unsupported covered])
    end

    it "keeps both cases until the second selector and learns nothing from an opaque guard" do
      answer = Class.new(Igniter::Variant) do
        cases_from Coverage, only: :misses
        case_of :paused, "Paused."
        case_of :early, "Early."
        case_of :selected, "Selected.", providers: Igniter::NonEmptyList[Symbol]
      end
      report = env.compilation_report do
        coverage = input :coverage, Coverage
        compute(:providers, returns: Igniter::List[Symbol], inputs: { list: coverage.providers }) { |list:| list }
        output :answer, answer do
          finish :outside, coverage.is.outside
          finish(:paused) { |coverage:| coverage.tag != :covered }
          finish(:early) { |providers:| providers.empty? }
          finish :unsupported, coverage.is.unsupported
          finish :selected, inputs: [:providers]
        end
      end
      expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      expect(report.findings.first.metadata).to include(finish: :early, phase: :prepare, remaining: %i[unsupported covered])
    end

    it "does not let a later finish hide an unsafe unused consumer" do
      report = env.compilation_report do
        coverage = input :coverage, Coverage
        compute(:providers, returns: Igniter::List[Symbol], inputs: { list: coverage.providers }) { |list:| list }
        compute(:unused, returns: Integer) { |providers:| providers.size }
        output :answer, Answer do
          finish :miss, coverage.in.misses
          finish :selected, inputs: [:providers]
        end
      end
      expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      expect(report.findings.first.metadata).not_to have_key(:finish)
    end

    it "does not reorder a projection across an explicit effect" do
      kernel = Igniter::Contracts.build_kernel(Igniter::Contracts::FlowControlPack)
      kernel.effects.register(:notify, ->(invocation:) { raise "unexpected effect: #{invocation}" })
      report = Igniter::Contracts.compilation_report(profile: kernel.finalize) do
        coverage = input :coverage, Coverage
        compute(:providers, returns: Igniter::List[Symbol], inputs: { list: coverage.providers }) { |list:| list }
        effect(:send, using: :notify) { {} }
        output :answer, Answer do
          finish :miss, coverage.in.misses
          finish :selected, inputs: [:providers]
        end
      end
      expect(report.findings.map(&:code)).to eq([:invalid_port_projection])
      expect(report.operations.map(&:name)).to eq(%i[coverage providers send miss selected answer])
    end

    it "keeps foreign references and graph declarations out of the output scope" do
      foreign = nil
      env.compile { foreign = input :coverage, Coverage }
      report = env.compilation_report do
        input :coverage, Coverage
        output :answer, Answer do
          finish :miss, foreign.in.misses
          finish :selected, inputs: { providers: port(:coverage).providers }
        end
      end
      expect(report.findings.map(&:code)).to include(:foreign_port_reference)
      expect do
        env.compile { output(:answer, Answer) { compute(:other, returns: Integer) { 1 } } }
      end.to raise_error(Igniter::Contracts::UnknownDslKeywordError, /compute.*output :answer/)
    end

    it "forbids ambiguous or empty blocks and raw exits" do
      expect do
        env.compile do
          finish(:outside) { true }
          output(:answer, Answer) { finish :unsupported }
        end
      end.to raise_error(ArgumentError, /flat and scoped/)
      expect do
        env.compile do
          output :answer, Answer do
            finish :outside
            outcome :outside, "Outside."
          end
        end
      end.to raise_error(ArgumentError, /outcome.*finish/)
      expect do
        env.compile do
          output :answer, Answer do
            outcome :outside, "Outside."
            finish :outside
          end
        end
      end.to raise_error(ArgumentError, /outcome.*finish/)
      expect do
        env.compile { output(:answer, Answer) { finish(:outside, depends_on: []) { {} } } }
      end.to raise_error(ArgumentError, /raw/)
      expect { env.compile { output(:answer, Answer) {} } }.to raise_error(ArgumentError, /at least one/)
    end
  end
end
