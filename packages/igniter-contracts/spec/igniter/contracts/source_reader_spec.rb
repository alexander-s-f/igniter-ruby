# frozen_string_literal: true

require "json"
require_relative "../../spec_helper"

module SourceReaderExample
  class Schedule < Igniter::Source
    fact :count, Integer
    fact :limit, Igniter::Option[Integer]
  end

  class Result < Igniter::Variant
    case_of :matched, "Available.", count: Integer
    case_of :idle, "Unavailable."
  end

  RSpec.describe "Scoped source readers" do
    let(:env) { Igniter::Contracts.with(Igniter::Contracts::SourcePack, Igniter::Contracts::FlowControlPack) }
    let(:graph) do
      env.compile do
        input :zip, String
        schedule = input :schedule, Schedule
        output :result, Result do
          finish :matched, inputs: { count: schedule.count } do |zip:, schedule:|
            zip.size == 5 && schedule.count.positive?
          end
          finish :idle
        end
      end
    end

    it "does not promote a potential read into prepare and shares a real read with materialize" do
      info = graph.describe
      expect(info.dig(:routes, :matched, :guard)).to eq(%i[zip schedule])
      expect(info.dig(:execution_plan, :readers)).to eq(matched: [:schedule])
      expect(info.dig(:execution_plan, :segments).first).to eq(finish: :matched, prepare: [], materialize: [:"schedule.count"])
      expect(info.dig(:types, Schedule.name, :facts, :count)).to eq("Integer")
      provider = double
      schedule = Schedule.bind(provider)
      skipped = env.execution_report(graph, inputs: { zip: "100010", schedule: })
      expect(skipped.explain[:finished_by]).to eq(:idle)
      expect(skipped.plan.find { |op| op[:node] == :matched }).to include(status: :completed, reads: [])
      expect(skipped.plan.find { |op| op[:kind] == :fact }).to include(status: :skipped)

      expect(provider).to receive(:count).once.and_return(1)
      report = env.execution_report(graph, inputs: { zip: "10001", schedule: })
      expect(report.success?).to be(true)
      reads = [{ path: [:schedule, :count], origin: :read }]
      expect(report.plan.find { |op| op[:kind] == :fact }).to include(origin: :reused)
      expect(report.plan.find { |op| op[:node] == :matched }).to include(reads:)
      expect(report.explain[:steps].last).to include(node: :matched, reads:)
      expect(report.trace.last).to include(node: :matched, status: :completed, reads:)
      expect { report.trace.last[:reads].first[:path] << :extra }.to raise_error(FrozenError)
      expect { report.trace.last[:reads].clear }.to raise_error(FrozenError)
    end

    it "records the original port of an aliased compute and shares nil and zero with another node" do
      query = env.compile do
        schedule = input :schedule, Schedule
        compute :available, returns: Integer, inputs: { calendar: schedule } do |calendar:|
          calendar.limit || calendar.count
        end
        output :result, Result do
          finish(:idle) { |available:, schedule:| available.zero? && schedule.limit.nil? && schedule.count.zero? }
          finish :matched, inputs: { count: :available }
        end
      end
      provider = double
      expect(provider).to receive(:limit).once.and_return(nil)
      expect(provider).to receive(:count).once.and_return(0)
      expect(query.describe.dig(:execution_plan, :readers)).to eq(available: [:schedule], idle: [:schedule])
      run = env.execute(query, inputs: { schedule: Schedule.bind(provider) })
      expect(run.finished_by).to eq(:idle)
      expect(run.explain[:steps].map { |step| step[:reads] }).to eq(
        %i[read reused].map { |origin| %i[limit count].map { |key| { path: [:schedule, key], origin: } } }
      )
    end

    it "pins a failed read at the caller, with the fact path but not the value or provider error" do
      [[:execution, RuntimeError.new("private detail")], [:admission, "private detail"]].each do |category, fault|
        provider = double
        expect(provider).to receive(:count).once do
          raise fault if fault.is_a?(Exception)

          fault
        end
        schedule = Schedule.bind(provider)
        2.times do
          report = env.execution_report(graph, inputs: { zip: "10001", schedule: })
          expect(report.failure).to include(category:, path: [:matched], kind: :finish)
          reads = [{ path: [:schedule, :count], origin: :failed }]
          expect(report.plan.find { |row| row[:node] == :matched }).to include(status: :failed, reads:)
          expect(report.explain[:steps].last).to include(status: :failed, reads:)
          expect(JSON.generate(report.to_h)).not_to include("private detail")
        end
      end
    end

    it "revokes the reader when the callable returns or raises without closing the binding" do
      captured = []
      query = env.compile do
        input :schedule, Schedule
        output :result, Result do
          finish :idle do |schedule:|
            captured << schedule
            raise "after read" if schedule.count.zero?

            true
          end
          finish :matched, inputs: { count: port(:schedule).count }
        end
      end
      [0, 1].each do |count|
        schedule = Schedule.bind(double(count:))
        report = env.execution_report(query, inputs: { schedule: })
        expect(report.success?).to eq(count.positive?)
        expect(report.explain[:steps].first[:reads]).to eq([{ path: [:schedule, :count], origin: :read }])
        expect { captured.last.count }.to raise_error(Igniter::Contracts::Error, /reader/)
        expect(schedule.read(:count)).to eq([:reused, count])
      end
    end

    it "keeps the guard's reads when the payload fails, without publishing an outcome" do
      captured = []
      query = env.compile do
        input :schedule, Schedule
        compute :price, returns: Integer do
          captured.first.count
        end
        output :result, Result do
          finish :matched, inputs: { count: :price } do |schedule:|
            captured << schedule
            schedule.count.positive?
          end
          finish :idle
        end
      end
      provider = double
      expect(provider).to receive(:count).once.and_return(2)
      report = env.execution_report(query, inputs: { schedule: Schedule.bind(provider) })
      expect(report.failure).to include(path: [:price], error_class: "Igniter::Contracts::Error")
      expect(report.explain).to include(finished_by: nil, outcomes: {})
      guard, price = report.explain[:steps]
      expect(guard).to include(node: :matched, status: :failed, reads: [{ path: %i[schedule count], origin: :read }])
      expect(price).to include(node: :price, status: :failed)
    end

    it "supports bracket access to declared names that collide with Ruby methods" do
      schema = Class.new(Igniter::Source) { fact :hash, Integer }
      provider = Class.new { def hash = 7 }.new
      query = env.compile do
        input :source, schema
        compute(:code, returns: Integer) { |source:| source[:hash] }
        output :result, Result do
          finish(:idle) { |code:| code.zero? }
          finish :matched, inputs: { count: :code }
        end
      end
      run = env.execute(query, inputs: { source: schema.bind(provider) })
      expect(run.output(:result).count).to eq(7)
      expect(run.explain[:steps].first[:reads]).to eq([{ path: %i[source hash], origin: :read }])
    end

    it "exposes schema methods, not arbitrary provider or binding methods" do
      query = env.compile do
        input :schedule, Schedule
        output :result, Result do
          finish :idle do |schedule:|
            schedule.close
            true
          end
          finish :matched, inputs: { count: port(:schedule).count }
        end
      end
      schedule = Schedule.bind(double)
      expect { env.execute(query, inputs: { schedule: }) }.to raise_error(NoMethodError, /close/)
      expect(schedule).not_to be_closed
    end

    it "does not enable readers in a linear fallback" do
      expect do
        env.compile do
          input :schedule, Schedule
          compute(:count, returns: Integer) { |schedule:| schedule.count }
          output :count, Integer
        end
      end.to raise_error(Igniter::Contracts::ValidationError, /plannable/)
    end
  end
end
