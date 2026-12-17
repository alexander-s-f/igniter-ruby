# frozen_string_literal: true

require_relative "../../spec_helper"

RSpec.describe "Igniter flow control" do
  let(:calls) { [] }
  let(:profile) do
    kernel = Igniter::Contracts.build_kernel(Igniter::Contracts::FlowControlPack)
    kernel.effects.register(:publish, ->(invocation:) { calls << invocation.payload })
    kernel.finalize
  end
  let(:graph) do
    Igniter::Contracts.compile(profile: profile) do
      input :count
      finish :empty, depends_on: :count do |count:|
        { state: :empty, ready: false } if count.zero?
      end
      effect(:receipt, using: :publish, depends_on: :count) { |count:| count }
      const :state, :published
      const :ready, true
      output :state
      output :ready
    end
  end

  def execute(count)
    Igniter::Contracts.execute(graph, inputs: { count: count }, profile: profile)
  end

  it "finishes without calling the effect or fabricating skipped state" do
    result = execute(0)
    expect(result.outputs.to_h).to eq(state: :empty, ready: false)
    expect(result.state.keys).to eq([:count])
    expect(result.finished_by).to eq(:empty)
    expect(result.to_h[:finished_by]).to eq(:empty)
    expect(calls).to be_empty
    report = Igniter::Contracts::Diagnostics.build_report(result: result, profile: profile)
    expect(report.section(:flow)).to eq(finished_by: :empty, skipped: %i[receipt state ready])
  end

  it "continues on nil and keeps each execution independent" do
    execute(0)
    result = execute(2)
    expect(result.finished_by).to be_nil
    expect(result.outputs.to_h).to eq(state: :published, ready: true)
    expect(calls).to eq([2])
    expect(execute(0).finished_by).to eq(:empty)
    expect(calls).to eq([2])
  end

  it "rejects ambiguous decisions and incomplete or surplus outputs before later work" do
    [false, :stop, {}, { value: 1, extra: 2 }, { "value" => 1 }].each do |decision|
      expect do
        Igniter::Contracts.with(Igniter::Contracts::FlowControlPack).run(inputs: {}) do
          finish(:bad) { decision }
          compute(:value) { raise "must not run" }
          output :value
        end
      end.to raise_error(Igniter::Contracts::Error, /finish :bad/)
    end
  end

  it "does not turn exceptions into normal completion" do
    expect { execute(nil) }.to raise_error(NoMethodError, /zero\?/)
    expect(calls).to be_empty
  end

  it "only permits prior data as dependencies and never exposes a finish as data" do
    expect do
      Igniter::Contracts.compile(profile: profile) do
        finish(:gate, depends_on: :later) { nil }
        compute(:later, depends_on: :gate) { 1 }
        output :gate
      end
    end.to raise_error(Igniter::Contracts::ValidationError, /later.*gate/)
  end

  it "requires a decision and keeps exits between inputs and outputs" do
    expect do
      Igniter::Contracts.compile(profile: profile) do
        const :value, 0
        output :value
        finish :late
        input :other
      end
    end.to raise_error(Igniter::Contracts::ValidationError) { |error|
      expect(error.message).to include("callable", "before outputs", "after inputs")
    }
  end
end
