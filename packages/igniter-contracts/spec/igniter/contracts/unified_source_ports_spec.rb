# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module UnifiedSourcePorts
  class Schedule < Igniter::Source
    fact :count, Integer
    fact :zone, String
  end

  class Result < Igniter::Variant
    case_of :idle, "No schedule required."
    case_of :matched, "Schedule checked.", count: Integer
  end

  RSpec.describe "Qualified source ports" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack) }
    let(:graph) do
      env.compile do
        schedule = input :schedule, Schedule
        input :count, Integer
        output :result, Result do
          finish(:idle) { |count:| count.zero? }
          finish :matched, inputs: { count: schedule.count }
        end
      end
    end

    it "plans only referenced facts, independently of same-named inputs, and only on the winning path" do
      info = graph.describe
      expect(info[:ports][:nodes]).to eq("schedule.count": "Integer")
      expect(info.dig(:routes, :matched, :inputs)).to eq(count: [:schedule, :count])
      expect(info.dig(:execution_plan, :segments).last).to eq(finish: :matched, prepare: [], materialize: [:"schedule.count"])
      provider = double
      schedule = Schedule.bind(provider)
      skipped = env.execution_report(graph, inputs: { schedule:, count: 0 })
      expect(skipped.success?).to be(true)
      expect(skipped.plan.find { |op| op[:kind] == :fact }).to include(status: :skipped, depends_on: [:schedule])
      expect(provider).to receive(:count).once.and_return(8)
      expect(env.execute(graph, inputs: { schedule:, count: 2 }).outputs.fetch(:result).count).to eq(8)
      repeated = env.execution_report(graph, inputs: { schedule:, count: 1 })
      expect(repeated.plan.find { |op| op[:kind] == :fact }).to include(path: [:"schedule.count"], origin: :reused)
      expect(repeated.plan.find { |op| op[:node] == :matched }[:bindings]).to eq(count: [:schedule, :count])
    end

    it "shares one producer per source path between compute and finish, not between bindings of one schema" do
      comparison = env.compile do
        a = input :a, Schedule
        b = input :b, Schedule
        compute(:delta, returns: Integer, inputs: { left: a.count, right: b[:count] }) { |left:, right:| left - right }
        output :result, Result do
          finish(:idle) { |delta:| delta.zero? }
          finish :matched, inputs: { count: a.count }
        end
      end
      paths = { left: [:a, :count], right: [:b, :count] }
      expect(comparison.describe.dig(:bindings, :delta, :inputs)).to eq(paths)
      run = env.execute(comparison, inputs: { a: Schedule.bind(double(count: 4)), b: Schedule.bind(double(count: 1)) })
      expect(run.state.fetch(:delta)).to eq(3)
      expect(run.outputs.fetch(:result).count).to eq(4)
      expect(run.explain[:steps].select { |step| step[:kind] == :fact }.map { |step| step[:node] })
        .to eq([:"a.count", :"b.count"])
    end

    it "caches rejection at the qualified producer and keeps the provider value out of reports" do
      provider = double
      expect(provider).to receive(:count).once.and_return("private detail")
      schedule = Schedule.bind(provider)
      2.times do
        report = env.execution_report(graph, inputs: { schedule:, count: 1 })
        expect(report.failure).to include(category: :admission, path: [:"schedule.count"], kind: :fact)
        expect(JSON.generate(report.to_h)).not_to include("private detail")
      end
    end

    it "rejects a conflicting qualified node name rather than reading from the wrong port" do
      expect do
        env.compile do
          schedule = input :schedule, Schedule
          input :"schedule.count", Integer
          output :result, Result do
            finish(:idle) { false }
            finish :matched, inputs: { count: schedule.count }
          end
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /duplicate/)
    end

    it "identifies the original path in projection and type errors" do
      { missing: :invalid_port_projection, zone: :port_type_mismatch }.each do |key, code|
        report = env.compilation_report do
          schedule = input :schedule, Schedule
          output :result, Result do
            finish(:idle) { false }
            finish :matched, inputs: { count: schedule[key] }
          end
        end
        expect(report.compiled_graph).to be_nil
        finding = report.findings.find { |issue| issue.code == code }
        expect(finding.metadata).to include(source: [:schedule, key], target: :count)
        expect(finding.message).to include("schedule.#{key}")
      end
    end

    it "does not turn output metadata into a source dependency" do
      expect do
        env.compile do
          input :schedule, Schedule
          input :value, String
          output :value, Integer, projections: { value: %i[schedule count] }
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /String -> value: Integer/)
    end

    it "keeps bindings out of a finish payload, even when its guard can read the same source" do
      expect do
        env.compile do
          schedule = input :schedule, Schedule
          output :result, Result do
            finish(:matched, inputs: { count: schedule }) { |schedule:| schedule.count.positive? }
            finish :idle
          end
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /source binding/)
    end

    it "refuses an unplanned fact" do
      expect do
        env.compile do
          schedule = input :schedule, Schedule
          compute(:value, returns: Integer, inputs: { n: schedule.count }) { |n:| n }
          output :value, Integer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /plannable/)
    end
  end
end
